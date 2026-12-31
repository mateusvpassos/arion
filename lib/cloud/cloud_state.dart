import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/widgets.dart';
import 'package:google_sign_in/google_sign_in.dart';
import '../core/pasta.dart';
import '../core/avisos.dart';
import '../core/chord_engine.dart';
import '../core/diff.dart';
import '../data/store.dart';
import '../models/song.dart';
import '../sync/desktop_auth.dart';
import 'cloud_config.dart';

/// Grupo compartilhado na nuvem.
class PedidoAcesso {
  final String email, nome;
  final DateTime? em;
  const PedidoAcesso(this.email, this.nome, this.em);
  factory PedidoAcesso.fromDoc(DocumentSnapshot<Map<String, dynamic>> d) {
    final j = d.data() ?? const {};
    return PedidoAcesso(
      d.id,
      (j['nome'] ?? '') as String,
      (j['em'] as Timestamp?)?.toDate(),
    );
  }
}

class Grupo {
  final String id, nome, dono;
  final List<String> membros;
  /// a biblioteca pessoal, criada sozinha no 1º login
  final bool pessoal;
  /// apagado pelo dono (as regras não deixam apagar o documento)
  final bool apagado;
  const Grupo(
    this.id,
    this.nome,
    this.dono,
    this.membros, {
    this.pessoal = false,
    this.apagado = false,
  });

  factory Grupo.fromDoc(DocumentSnapshot<Map<String, dynamic>> d) {
    final j = d.data() ?? const {};
    return Grupo(
      d.id,
      (j['nome'] ?? '') as String,
      (j['dono'] ?? '') as String,
      ((j['membros'] as List?) ?? const []).cast<String>(),
      // grupos antigos não têm o campo: a pessoal era "Biblioteca de <nome>"
      pessoal:
          j['pessoal'] == true ||
          (j['pessoal'] == null &&
              ((j['nome'] ?? '') as String).startsWith('Biblioteca de ')),
      apagado: j['apagado'] == true,
    );
  }
}

/// Mudança proposta por quem não pode editar a música.
class Sugestao {
  final String id, songId, titulo, por, porNome, status, dono;
  final String decididoPor, decididoPorNome, motivo, nota;
  final int base; // revisão da música quando foi sugerida
  final Song song;
  final DateTime? em, decididoEm;
  final bool acervo; // sugestão p/ o acervo geral (não p/ o grupo)

  const Sugestao({
    required this.id,
    required this.songId,
    required this.titulo,
    required this.por,
    required this.porNome,
    required this.status,
    required this.dono,
    required this.decididoPor,
    required this.decididoPorNome,
    required this.motivo,
    required this.nota,
    required this.base,
    required this.song,
    this.em,
    this.decididoEm,
    this.acervo = false,
  });

  bool get pendente => status == 'pendente';

  factory Sugestao.fromDoc(
    DocumentSnapshot<Map<String, dynamic>> d, {
    bool acervo = false,
  }) {
    final j = d.data() ?? const {};
    return Sugestao(
      acervo: acervo,
      id: d.id,
      songId: (j['songId'] ?? '') as String,
      titulo: (j['titulo'] ?? '') as String,
      por: (j['por'] ?? '') as String,
      porNome: (j['porNome'] ?? '') as String,
      status: (j['status'] ?? 'pendente') as String,
      dono: (j['dono'] ?? '') as String,
      decididoPor: (j['decididoPor'] ?? '') as String,
      decididoPorNome: (j['decididoPorNome'] ?? '') as String,
      motivo: (j['motivo'] ?? '') as String,
      nota: (j['nota'] ?? '') as String,
      base: ((j['base'] ?? 0) as num).toInt(),
      song: Song.fromJson(normFirestore(j['song'] ?? {'id': '', 'title': ''})),
      em: dataFirestore(j['em']),
      decididoEm: dataFirestore(j['decididoEm']),
    );
  }
}

/// Retrato de uma gravação da música (histórico).
class Versao {
  final String id, por, porNome, acao;
  final int n;
  final Song song;
  final DateTime? em;
  final List<String> resumo;
  const Versao(
    this.id,
    this.n,
    this.song,
    this.por,
    this.porNome,
    this.acao,
    this.em,
    this.resumo,
  );

  factory Versao.fromDoc(DocumentSnapshot<Map<String, dynamic>> d) {
    final j = d.data() ?? const {};
    return Versao(
      d.id,
      ((j['n'] ?? 0) as num).toInt(),
      Song.fromJson(normFirestore(j['song'])),
      (j['por'] ?? '') as String,
      (j['porNome'] ?? '') as String,
      (j['acao'] ?? '') as String,
      dataFirestore(j['em']),
      ((j['resumo'] as List?) ?? const []).cast<String>(),
    );
  }
}

/// Mapa do Firestore -> JSON puro (mapas aninhados vêm com tipos genéricos
/// que os fromJson do modelo não aceitam).
Map<String, dynamic> normFirestore(dynamic m) =>
    jsonDecode(jsonEncode(m)) as Map<String, dynamic>;

DateTime? dataFirestore(dynamic v) {
  if (v is Timestamp) return v.toDate();
  if (v is String) return DateTime.tryParse(v);
  return null;
}

/// Liga a biblioteca local (AppState) ao grupo no Firestore.
///
/// A tela continua lendo o AppState; aqui só se leva o que muda daqui p/ a
/// nuvem (com versão e autor) e o que chega de lá p/ cá. Quem não pode
/// editar uma música manda sugestão — as regras do servidor
/// (firebase/firestore.rules) garantem isso mesmo se o app errar.
class CloudState extends ChangeNotifier with WidgetsBindingObserver {
  final AppState app;
  CloudState(this.app, {FirebaseFirestore? banco}) : _banco = banco; // banco: só nos testes

  bool get disponivel => CloudConfig.ligado;
  User? user;
  String get eu => (user?.email ?? '').toLowerCase();
  String get nome {
    final n = user?.displayName ?? '';
    return n.isNotEmpty ? n : eu.split('@').first;
  }

  List<Grupo> grupos = [];
  Grupo? grupo;
  bool get ativa => user != null && grupo != null;

  /// Já entrou num grupo antes neste aparelho (vai religar ao abrir).
  bool get vaiUsarGrupo => disponivel && _grupoSalvo.isNotEmpty;
  bool get souDonoDoGrupo => grupo != null && grupo!.dono == eu;

  /// dono -> e-mails que podem editar tudo dele
  final Map<String, List<String>> confianca = {};

  /// e-mail -> nome
  final Map<String, String> nomes = {};

  List<Sugestao> sugestoes = [];
  String? erro;
  bool ocupado = false;
  bool carregou = false; // primeira leitura das músicas do grupo chegou

  final Set<String> _songsNaNuvem = {}, _setsNaNuvem = {};
  final Map<String, Song> _ultimaDaNuvem = {};
  final List<StreamSubscription> _subs = [];
  StreamSubscription? _authSub, _gruposSub;
  final Map<String, Song> _pendSongs = {};
  final Map<String, Setlist> _pendSets = {};
  Timer? _flushTimer;
  String _grupoSalvo = '';

  final FirebaseFirestore? _banco;
  FirebaseFirestore get _db => _banco ?? FirebaseFirestore.instance;
  FirebaseFirestore get db => _db;
  DocumentReference<Map<String, dynamic>> get _g =>
      _db.collection('grupos').doc(grupo!.id);

  String nomeDe(String email) {
    if (email.isEmpty) return '';
    if (email == eu) return nome;
    return nomes[email] ?? email.split('@').first;
  }

  // ---------------- início ----------------

  Future<void> init() async {
    app.localSongHooks.add(_onLocalSong);
    app.localSetlistHooks.add(_onLocalSetlist);
    app.localDeleteHooks.add(_onLocalDelete);
    app.localRestoreHooks.add(_onLocalRestore);
    if (!disponivel) return;
    WidgetsBinding.instance.addObserver(this);
    _grupoSalvo = await _lePrefs();
    _authSub = FirebaseAuth.instance.authStateChanges().listen((u) async {
      user = u;
      await _conferirLiberacao();
      _ouvirAcesso();
      _ouvirGrupos();
      notifyListeners();
    });
  }

  // ---------------- liberação ----------------
  // O login Google é aberto a qualquer conta, mas as regras do Firestore só
  // deixam usar a nuvem quem está em liberados/{email} (senão qualquer um
  // gastaria a cota do projeto). Convidar p/ um grupo libera a pessoa.

  /// dono do app: liberado sem precisar de ninguém (igual a admin() nas regras)
  static const _admins = {'mviniciusdospassos@gmail.com'};

  /// null = ainda conferindo (ou sem internet na primeira vez)
  bool? liberado;

  Future<void> _conferirLiberacao() async {
    liberado = null;
    if (user == null || !disponivel) return;
    if (_admins.contains(eu)) {
      liberado = true;
      return;
    }
    try {
      liberado = (await _db.collection('liberados').doc(eu).get()).exists;
    } catch (_) {
      liberado = null;
    }
  }

  /// "Já fui liberado": confere de novo sem precisar sair e entrar.
  Future<void> conferirLiberacao() async {
    await _conferirLiberacao();
    _ouvirAcesso();
    _ouvirGrupos();
    notifyListeners();
  }

  // ---------------- pedido de acesso ----------------
  // Quem não foi liberado pede com um toque (pedidos/{email}); o dono do app
  // vê a lista e libera. Liberado, o app de quem pediu abre sozinho.

  /// quem não foi liberado: null = conferindo, false = não pediu, true = pediu
  bool? pedi;

  /// dono do app: pedidos esperando
  List<PedidoAcesso> pedidos = [];
  bool get souAdmin => _admins.contains(eu);
  StreamSubscription? _liberacaoSub, _pedidosSub;

  void _ouvirAcesso() {
    _liberacaoSub?.cancel();
    _liberacaoSub = null;
    _pedidosSub?.cancel();
    _pedidosSub = null;
    pedidos = [];
    if (user == null || !disponivel) return;
    if (liberado == false) {
      pedi = null;
      _db.collection('pedidos').doc(eu).get().then((d) {
        pedi = d.exists;
        notifyListeners();
      }, onError: (_) {});
      _liberacaoSub = _db.collection('liberados').doc(eu).snapshots().listen((
        d,
      ) {
        if (d.exists) conferirLiberacao();
      }, onError: (_) {});
    }
    // liberado (pelo pedido ou por convite): o pedido que sobrou sai da lista
    if (liberado == true && !souAdmin) {
      final ref = _db.collection('pedidos').doc(eu);
      ref.get().then((d) {
        if (d.exists) ref.delete().catchError((_) {});
      }, onError: (_) {});
    }
    if (souAdmin) {
      _pedidosSub = _db
          .collection('pedidos')
          .orderBy('em')
          .snapshots()
          .listen((q) {
            pedidos = q.docs.map(PedidoAcesso.fromDoc).toList();
            notifyListeners();
          }, onError: (_) {});
    }
  }

  Future<void> pedirAcesso() async {
    erro = null;
    final n = nome.length > 80 ? nome.substring(0, 80) : nome;
    try {
      final f = _db.collection('pedidos').doc(eu).set({
        'em': FieldValue.serverTimestamp(),
        'nome': n,
      });
      avisos.acompanhar(f, const Msg('Pedindo acesso…', 'Pedido enviado'));
      await f;
      pedi = true;
    } catch (_) {
      // o aviso na tela já diz o que houve
    }
    notifyListeners();
  }

  /// Libera quem pediu (como convidar, mas sem grupo: a pessoa ganha a
  /// biblioteca pessoal e você a convida p/ um grupo quando quiser).
  Future<void> liberarPedido(PedidoAcesso p) async {
    final b = _db.batch()
      ..set(_db.collection('liberados').doc(p.email), {
        'por': eu,
        'em': FieldValue.serverTimestamp(),
      })
      ..delete(_db.collection('pedidos').doc(p.email));
    await _semEsperar(
      b.commit(),
      Msg('Liberando…', '${p.nome.isEmpty ? p.email : p.nome} já pode usar o Arion'),
    );
  }

  Future<void> recusarPedido(PedidoAcesso p) =>
      _semEsperar(
        _db.collection('pedidos').doc(p.email).delete(),
        const Msg('Recusando…', 'Pedido recusado'),
      );

  Future<File> _prefsFile() async {
    final dir = await pastaDados();
    return File('${dir.path}/cloud_prefs.json');
  }

  Future<String> _lePrefs() async {
    try {
      final f = await _prefsFile();
      if (await f.exists()) {
        return ((jsonDecode(await f.readAsString()) as Map)['grupoId'] ?? '')
            as String;
      }
    } catch (_) {}
    return '';
  }

  Future<void> _gravaPrefs() async {
    try {
      await (await _prefsFile()).writeAsString(
        jsonEncode({'grupoId': grupo?.id ?? ''}),
      );
    } catch (_) {}
  }

  // ---------------- login ----------------

  Future<void> entrar() async {
    erro = null;
    try {
      if (DesktopAuth.ativo) {
        // login no navegador (client "App para computador", liberado
        // no Firebase em Authentication > Google > IDs de cliente externos)
        final d = DesktopAuth.instance;
        await d.entrar();
        final accessToken = await d.accessToken();
        await FirebaseAuth.instance.signInWithCredential(
          GoogleAuthProvider.credential(
            idToken: d.idToken,
            accessToken: accessToken,
          ),
        );
        return;
      }
      final gsi = GoogleSignIn(
        scopes: const ['email'],
        serverClientId: CloudConfig.webClientId,
      );
      final acc = await gsi.signIn();
      if (acc == null) return;
      final a = await acc.authentication;
      await FirebaseAuth.instance.signInWithCredential(
        GoogleAuthProvider.credential(
          idToken: a.idToken,
          accessToken: a.accessToken,
        ),
      );
    } catch (e) {
      erro = 'Não foi possível entrar: $e';
      notifyListeners();
    }
  }

  /// Só no emulador do Firebase: entra com qualquer e-mail (sem Google).
  Future<void> entrarTeste(String email, String nomeTeste) async {
    final cred = GoogleAuthProvider.credential(
      idToken: jsonEncode({
        'sub': email.toLowerCase(),
        'email': email.toLowerCase(),
        'email_verified': true,
        'name': nomeTeste,
      }),
    );
    final r = await FirebaseAuth.instance.signInWithCredential(cred);
    if ((r.user?.displayName ?? '').isEmpty) {
      await r.user?.updateDisplayName(nomeTeste);
      await r.user?.reload();
      user = FirebaseAuth.instance.currentUser;
    }
  }

  Future<void> sair() async {
    await _flush();
    _pararGrupo();
    _grupoSalvo = '';
    await _gravaPrefs();
    await FirebaseAuth.instance.signOut();
    try {
      if (!DesktopAuth.ativo) await GoogleSignIn().signOut();
    } catch (_) {}
    grupos = [];
    notifyListeners();
  }

  /// Pede a exclusão da conta e de tudo dela na nuvem: o dono do app roda
  /// firebase/excluir-contas.mjs. Sai da conta neste aparelho.
  Future<bool> pedirExclusao() async {
    erro = null;
    try {
      await _db.collection('exclusoes').doc(eu).set({
        'em': FieldValue.serverTimestamp(),
        'nome': nome,
      }).timeout(const Duration(seconds: 10));
    } catch (e) {
      erro = 'Não deu para pedir a exclusão (precisa de internet): $e';
      notifyListeners();
      return false;
    }
    await sair();
    return true;
  }

  // ---------------- ações com aviso ----------------

  static const _salvo = Msg('Salvando…', 'Salvo');

  /// Faz [f] e manda já p/ a nuvem o que ela mudou, com um aviso só na tela.
  /// Sem isto a mudança sobe calada (tom, capo, velocidade, ordem...).
  Future<Resultado> acao(Msg m, VoidCallback f) => avisos.emLote(m, () {
    f();
    _flush();
  });

  void excluirMusica(Song s) => _excluir(s.title, 'excluída', () => app.deleteSong(s.id));

  void excluirRepertorio(Setlist sl) =>
      _excluir(sl.name, 'excluído', () => app.deleteSetlist(sl.id));

  void _excluir(String nome, String feito, VoidCallback Function() f) {
    late final VoidCallback volta;
    acao(
      Msg(
        'Excluindo “$nome”…',
        '“$nome” foi $feito',
        desfazer: () => acao(
          Msg('Trazendo “$nome” de volta…', '“$nome” está de volta'),
          () => volta(),
        ),
      ),
      () => volta = f(),
    );
  }

  // ---------------- grupos ----------------

  void _ouvirGrupos() {
    _gruposSub?.cancel();
    _gruposSub = null;
    if (user == null) {
      _pararGrupo();
      _ouvirPendentesOutros();
      return;
    }
    _gruposSub = _db
        .collection('grupos')
        .where('membros', arrayContains: eu)
        // com metadados: sem isto, "o servidor confirmou que não há grupo" não
        // chega, e a conta nova ficava sem a biblioteca
        .snapshots(includeMetadataChanges: true)
        .listen(
          (q) {
            grupos = q.docs.map(Grupo.fromDoc).where((g) => !g.apagado).toList()
              // a minha pessoal primeiro, depois por nome
              ..sort((a, b) {
                final pa = a.pessoal && a.dono == eu;
                final pb = b.pessoal && b.dono == eu;
                if (pa != pb) return pa ? -1 : 1;
                return a.nome.compareTo(b.nome);
              });
            // sem a minha biblioteca pessoal (confirmado pelo servidor): cria
            // na nuvem — tudo fica no Firebase sem precisar apertar nada. Quem
            // entrou por convite também ganha a sua (antes só tinha o grupo).
            if (!grupos.any((x) => x.pessoal && x.dono == eu) &&
                !q.metadata.isFromCache &&
                !_criando &&
                liberado == true) {
              _criando = true;
              criarGrupo('Biblioteca de $nome', pessoal: true)
                  .whenComplete(() => _criando = false);
              if (grupos.isEmpty) return;
            }
            final atual = grupo == null
                ? null
                : grupos.where((x) => x.id == grupo!.id).firstOrNull;
            if (grupo != null && atual == null) {
              // tiraram este aparelho do grupo
              _pararGrupo();
            } else if (atual != null) {
              grupo = atual;
            } else {
              final salvo = grupos
                  .where((x) => x.id == _grupoSalvo)
                  .firstOrNull;
              // nada escolhido ainda neste aparelho: abre a minha biblioteca
              final minha = grupos
                  .where((x) => x.pessoal && x.dono == eu)
                  .firstOrNull;
              final escolhido =
                  salvo ?? minha ?? (grupos.length == 1 ? grupos.first : null);
              if (escolhido != null) _abrirGrupo(escolhido);
            }
            _ouvirPendentesOutros();
            notifyListeners();
          },
          onError: (e) {
            erro = '$e';
            notifyListeners();
          },
        );
  }

  bool _criando = false;

  Future<void> criarGrupo(String nomeGrupo, {bool pessoal = false}) async {
    final ref = _db.collection('grupos').doc();
    erro = null;
    try {
      // espera o servidor: antes as leituras do grupo saíam antes dele
      // existir lá e voltavam "permission denied"
      final f = ref.set({
        'nome': nomeGrupo,
        'dono': eu,
        'membros': [eu],
        'pessoal': pessoal,
        'criadoEm': FieldValue.serverTimestamp(),
      });
      avisos.acompanhar(
        f,
        pessoal
            ? const Msg.calado('Criar a sua biblioteca na nuvem')
            : Msg('Criando o grupo…', 'Grupo “$nomeGrupo” criado'),
      );
      await f;
    } catch (_) {
      return; // o aviso na tela já diz o que houve
    }
    final novo = Grupo(ref.id, nomeGrupo, eu, [eu], pessoal: pessoal);
    if (grupo == null) {
      _abrirGrupo(novo);
    } else if (!grupos.any((x) => x.id == novo.id)) {
      // já tem um em uso: o novo só aparece na lista
      grupos = [...grupos, novo];
    }
    notifyListeners();
  }

  /// Troca o grupo em uso no app. Tira deste aparelho o que era do grupo
  /// anterior (continua salvo lá); senão ia parar no grupo novo.
  // ---------------- sugestões nos OUTROS grupos ----------------
  // Só a contagem das que esperam por mim (sou o dono da música): p/ decidir,
  // abre o grupo. Antes elas ficavam invisíveis até trocar de grupo.

  final Map<String, int> pendentesOutros = {};
  final Map<String, StreamSubscription> _subsOutros = {};
  int get totalPendentesOutros => pendentesOutros.values.fold(0, (a, b) => a + b);

  void _ouvirPendentesOutros() {
    final ids = {
      if (user != null)
        for (final g in grupos)
          if (g.id != grupo?.id) g.id,
    };
    for (final id in _subsOutros.keys.toList()) {
      if (ids.contains(id)) continue;
      _subsOutros.remove(id)?.cancel();
      pendentesOutros.remove(id);
    }
    for (final g in grupos) {
      if (!ids.contains(g.id) || _subsOutros.containsKey(g.id)) continue;
      _subsOutros[g.id] = _ref(g)
          .collection('sugestoes')
          .where('status', isEqualTo: 'pendente')
          .where('dono', isEqualTo: eu)
          .snapshots()
          .listen((q) {
            pendentesOutros[g.id] = q.size;
            notifyListeners();
          }, onError: (_) {});
    }
  }

  void escolherGrupo(Grupo g) {
    if (grupo?.id == g.id) return;
    avisos.semDesfazer();
    if (grupo != null) {
      _flush();
      app.esquecer(songs: Set.of(_songsNaNuvem), setlists: Set.of(_setsNaNuvem));
    }
    _pararGrupo();
    _abrirGrupo(g);
    _ouvirPendentesOutros();
    notifyListeners();
  }

  DocumentReference<Map<String, dynamic>> _ref(Grupo g) =>
      _db.collection('grupos').doc(g.id);

  Future<void> renomearGrupo(Grupo g, String novoNome) async {
    final n = novoNome.trim();
    if (n.isEmpty || g.dono != eu) return;
    await _semEsperar(
      _ref(g).update({'nome': n}),
      const Msg('Renomeando…', 'Nome do grupo mudado'),
    );
  }

  /// Só o dono; a biblioteca pessoal não se apaga.
  Future<void> apagarGrupo(Grupo g) async {
    if (g.dono != eu || g.pessoal) return;
    if (grupo?.id == g.id) {
      final minha = grupos.where((x) => x.pessoal && x.dono == eu).firstOrNull;
      if (minha != null) escolherGrupo(minha);
    }
    await _semEsperar(
      _ref(g).update({'apagado': true}),
      Msg(
        'Apagando “${g.nome}”…',
        'Grupo “${g.nome}” apagado',
        desfazer: () => _semEsperar(
          _ref(g).update({'apagado': false}),
          Msg('Trazendo “${g.nome}” de volta…', '“${g.nome}” está de volta'),
        ),
      ),
    );
  }

  Future<void> convidar(String email, [Grupo? em]) async {
    final g = em ?? grupo;
    final e = email.trim().toLowerCase();
    if (g == null || e.isEmpty || g.membros.contains(e)) return;
    await avisos.emLote(Msg('Adicionando $e…', '$e entrou em ${g.nome}'), () {
      // convidar libera a pessoa p/ usar a nuvem (ver "liberação")
      _semEsperar(
        _db.collection('liberados').doc(e).set({
          'por': eu,
          'em': FieldValue.serverTimestamp(),
        }),
      );
      _semEsperar(
        _ref(g).update({
          'membros': FieldValue.arrayUnion([e]),
        }),
      );
    });
  }

  Future<void> remover(String email, [Grupo? em]) async {
    final g = em ?? grupo;
    if (g == null || email == g.dono) return;
    await _semEsperar(
      _ref(g).update({
        'membros': FieldValue.arrayRemove([email]),
      }),
      Msg('Tirando do grupo…', '${nomeDe(email)} saiu de ${g.nome}'),
    );
  }

  /// Quem pode editar TODAS as minhas músicas e repertórios sem pedir.
  Future<void> setConfianca(List<String> emails, [Grupo? em]) async {
    if (user == null) return;
    final g = em ?? grupo;
    // vale p/ o acervo geral e p/ o grupo
    await avisos.emLote(_salvo, () {
      _semEsperar(
        _db.collection('confianca').doc(eu).set({'editores': emails}),
      );
      if (g == null) return;
      _semEsperar(
        _ref(g).collection('confianca').doc(eu).set({'editores': emails}),
      );
    });
  }

  /// Quem eu deixei editar tudo meu neste grupo.
  Stream<List<String>> confiancaEm(Grupo g) => _ref(g)
      .collection('confianca')
      .doc(eu)
      .snapshots()
      .map((d) => ((d.data()?['editores'] as List?) ?? const []).cast<String>());

  // ---------------- músicas de um grupo (em uso ou não) ----------------

  Stream<List<Song>> musicasDe(Grupo g) =>
      _ref(g).collection('musicas').snapshots().map(
        (q) => q.docs
            .where((d) => d.data()['apagada'] != true)
            .map((d) => Song.fromJson(normFirestore(d.data())))
            .toList()
          ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase())),
      );

  Stream<List<Setlist>> repertoriosDe(Grupo g) =>
      _ref(g).collection('repertorios').snapshots().map(
        (q) => q.docs
            .where((d) => d.data()['apagada'] != true)
            .map((d) => Setlist.fromJson(normFirestore(d.data())))
            .toList()
          ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())),
      );

  /// Põe no grupo cópias destas músicas do acervo (quem põe é o dono da
  /// cópia). [ja] = de quais músicas do acervo o grupo já tem cópia.
  Future<void> adicionarAoGrupo(
    Grupo g,
    List<Song> doAcervo,
    Set<String> ja,
  ) async {
    final novas = doAcervo.where((v) => !ja.contains(v.id)).toList();
    if (novas.isEmpty) return;
    await acao(
      Msg('Adicionando ao grupo…', '${novas.length} música(s) no grupo'),
      () => _porNoGrupo(g, novas),
    );
  }

  void _porNoGrupo(Grupo g, List<Song> novas) {
    for (final v in novas) {
      final c = v.copy()
        ..id = ChordEngine.uid()
        ..dono = ''
        ..donoNome = ''
        ..editores = []
        ..versao = 0
        ..por = ''
        ..porNome = ''
        ..baseId = v.id
        ..baseRev = v.versao;
      if (grupo?.id == g.id) {
        // em uso: entra pelo app e sobe pelo caminho normal
        app.upsertSong(c);
        continue;
      }
      c
        ..dono = eu
        ..donoNome = nome
        ..versao = 1
        ..por = eu
        ..porNome = nome
        ..updatedAt = DateTime.now();
      final ref = _ref(g).collection('musicas').doc(c.id);
      final b = _db.batch()
        ..set(ref, {...c.toJson(), 'apagada': false})
        ..set(ref.collection('versoes').doc(), {
          'n': 1,
          'song': c.toJson(),
          'por': eu,
          'porNome': nome,
          'em': FieldValue.serverTimestamp(),
          'acao': 'criou',
          'resumo': const <String>[],
        });
      _semEsperar(b.commit());
    }
  }

  /// Tira a música do grupo (só quem é dono dela).
  Future<void> tirarDoGrupo(Grupo g, Song s) async {
    if (s.dono != eu) return;
    if (grupo?.id == g.id) {
      excluirMusica(s);
      return;
    }
    final ref = _ref(g).collection('musicas').doc(s.id);
    await _semEsperar(
      ref.update(_apagada()),
      Msg(
        'Tirando “${s.title}” do grupo…',
        '“${s.title}” saiu do grupo',
        desfazer: () => _semEsperar(
          ref.update(_viva()),
          Msg('Trazendo “${s.title}” de volta…', '“${s.title}” voltou para o grupo'),
        ),
      ),
    );
  }

  /// Muda só campos de ligação (ex.: de qual versão do acervo veio), sem
  /// criar revisão nova.
  Future<void> atualizarCampos(Song s, Map<String, dynamic> campos) async {
    app.touch();
    if (!ativa || !_songsNaNuvem.contains(s.id) || !podeEditarSong(s)) return;
    final ref = _g.collection('musicas').doc(s.id);
    // No Android as gravações saem em paralelo: logo depois de criar, esta
    // chegava antes da música e o servidor recusava. Sem internet a criação
    // não confirma, mas em 2 s já está na fila, na frente desta.
    final antes = _subindo[s.id];
    if (antes != null) {
      try {
        await antes.timeout(const Duration(seconds: 2), onTimeout: () {});
      } catch (_) {
        return; // a música não subiu, e o aviso na tela já disse
      }
    }
    await _semEsperar(ref.update(campos));
  }

  void _abrirGrupo(Grupo g) {
    grupo = g;
    carregou = false;
    app.cloudAtiva = true;
    _gravaPrefs();
    _subs.add(
      _g.collection('musicas').snapshots().listen(_onMusicas, onError: _onErro),
    );
    _subs.add(
      _g
          .collection('repertorios')
          .snapshots()
          .listen(_onRepertorios, onError: _onErro),
    );
    _subs.add(
      _g.collection('confianca').snapshots().listen((q) {
        confianca
          ..clear()
          ..addEntries(
            q.docs.map(
              (d) => MapEntry(
                d.id,
                ((d.data()['editores'] as List?) ?? const []).cast<String>(),
              ),
            ),
          );
        notifyListeners();
      }, onError: _onErro),
    );
    _subs.add(
      _g.collection('pessoas').snapshots().listen((q) {
        nomes
          ..clear()
          ..addEntries(
            q.docs.map(
              (d) => MapEntry(d.id, (d.data()['nome'] ?? '') as String),
            ),
          );
        notifyListeners();
      }, onError: _onErro),
    );
    // pendentes (p/ quem decide) + as minhas, de qualquer situação
    final pend = <String, Sugestao>{}, minhas = <String, Sugestao>{};
    void junta() {
      sugestoes = {...minhas, ...pend}.values.toList()
        ..sort((a, b) => (b.em ?? DateTime(0)).compareTo(a.em ?? DateTime(0)));
      notifyListeners();
    }

    _subs.add(
      _g
          .collection('sugestoes')
          .where('status', isEqualTo: 'pendente')
          .snapshots()
          .listen((q) {
            pend
              ..clear()
              ..addEntries(
                q.docs.map((d) => MapEntry(d.id, Sugestao.fromDoc(d))),
              );
            junta();
          }, onError: _onErro),
    );
    _subs.add(
      _g.collection('sugestoes').where('por', isEqualTo: eu).snapshots().listen(
        (q) {
          minhas
            ..clear()
            ..addEntries(
              q.docs.map((d) => MapEntry(d.id, Sugestao.fromDoc(d))),
            );
          junta();
        },
        onError: _onErro,
      ),
    );
    // meu nome p/ os outros verem
    _semEsperar(
      _g.collection('pessoas').doc(eu).set({
        'nome': nome,
        'visto': FieldValue.serverTimestamp(),
      }),
    );
  }

  void _pararGrupo() {
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    grupo = null;
    app.cloudAtiva = false;
    _songsNaNuvem.clear();
    _setsNaNuvem.clear();
    _ultimaDaNuvem.clear();
    sugestoes = [];
    confianca.clear();
    carregou = false;
  }

  int _tentativas = 0;
  Timer? _religar;

  // leitura negada logo após criar/entrar no grupo (o servidor ainda não
  // tinha visto) derruba a escuta: religa algumas vezes antes de desistir
  void _onErro(Object e) {
    final g = grupo;
    if (g != null &&
        e is FirebaseException &&
        e.code == 'permission-denied' &&
        _tentativas < 5 &&
        !(_religar?.isActive ?? false)) {
      _tentativas++;
      _religar = Timer(Duration(seconds: 2 * _tentativas), () {
        if (grupo?.id != g.id) return;
        _pararGrupo();
        _abrirGrupo(g);
        notifyListeners();
      });
      return;
    }
    erro = '$e';
    notifyListeners();
  }

  // ---------------- permissões ----------------

  bool podeEditarSong(Song s) =>
      !ativa ||
      Permissao.podeEditar(
        eu: eu,
        dono: s.dono,
        editores: s.editores,
        confianca: confianca,
      );

  bool podeEditarSetlist(Setlist sl) =>
      !ativa ||
      Permissao.podeEditar(
        eu: eu,
        dono: sl.dono,
        editores: sl.editores,
        confianca: confianca,
      );

  bool souDono(String dono) => !ativa || dono.isEmpty || dono == eu;

  /// Só o dono escolhe quem mais pode editar esta música/repertório.
  Future<void> setEditoresSong(Song s, List<String> emails) async {
    if (!souDono(s.dono)) return;
    s.editores = List.of(emails);
    app.touch();
    await _semEsperar(
      _g.collection('musicas').doc(s.id).update({'editores': emails}),
      _salvo,
    );
  }

  Future<void> setEditoresSetlist(Setlist sl, List<String> emails) async {
    if (!souDono(sl.dono)) return;
    sl.editores = List.of(emails);
    app.touch();
    await _semEsperar(
      _g.collection('repertorios').doc(sl.id).update({'editores': emails}),
      _salvo,
    );
  }

  // ---------------- daqui p/ a nuvem ----------------

  /// Músicas/repertórios deste aparelho que ainda não estão no grupo.
  int get songsSoAqui =>
      app.songs.where((s) => !_songsNaNuvem.contains(s.id)).length;
  int get setsSoAqui =>
      app.setlists.where((s) => !_setsNaNuvem.contains(s.id)).length;

  /// Manda p/ o grupo o que só existe aqui (quem manda vira o dono).
  Future<void> enviarBiblioteca() async {
    if (!ativa) return;
    for (final s in app.songs) {
      if (!_songsNaNuvem.contains(s.id)) _pendSongs[s.id] = s;
    }
    for (final sl in app.setlists) {
      if (!_setsNaNuvem.contains(sl.id)) _pendSets[sl.id] = sl;
    }
    await _flush();
  }

  void _onLocalSong(Song s) {
    if (!ativa || !podeEditarSong(s)) return;
    _pendSongs[s.id] = s;
    _agendar();
  }

  void _onLocalSetlist(Setlist sl) {
    if (!ativa || !podeEditarSetlist(sl)) return;
    _pendSets[sl.id] = sl;
    _agendar();
  }

  // junta toques seguidos (capo +, +, +) numa versão só
  void _agendar() {
    _flushTimer?.cancel();
    _flushTimer = Timer(const Duration(milliseconds: 1500), _flush);
  }

  Future<void> _flush() async {
    _flushTimer?.cancel();
    if (!ativa) return;
    final songs = _pendSongs.values.toList();
    final sets = _pendSets.values.toList();
    _pendSongs.clear();
    _pendSets.clear();
    for (final s in songs) {
      _gravarSong(s, acao: _songsNaNuvem.contains(s.id) ? 'editou' : 'criou');
    }
    for (final sl in sets) {
      final novo = !_setsNaNuvem.contains(sl.id);
      if (novo && sl.dono.isEmpty) {
        sl
          ..dono = eu
          ..donoNome = nome;
      }
      sl
        ..por = eu
        ..porNome = nome;
      _setsNaNuvem.add(sl.id);
      _semEsperar(
        _g.collection('repertorios').doc(sl.id).set({
          ...sl.toJson(),
          'apagada': false,
        }),
        Msg.calado('Salvar “${sl.name}”'),
      );
    }
    if (songs.isNotEmpty || sets.isNotEmpty) app.touch();
  }

  /// Grava a música e um retrato dela no histórico, no mesmo lote.
  void _gravarSong(Song s, {required String acao}) {
    final novo = !_songsNaNuvem.contains(s.id);
    if (novo && s.dono.isEmpty) {
      s
        ..dono = eu
        ..donoNome = nome;
    }
    final antes = _ultimaDaNuvem[s.id];
    s
      ..versao = (antes?.versao ?? s.versao) + 1
      ..por = eu
      ..porNome = nome;
    final resumo = antes == null
        ? const <String>[]
        : AppState.resumoMudancas(antes, s);
    final ref = _g.collection('musicas').doc(s.id);
    final b = _db.batch()
      ..set(ref, {...s.toJson(), 'apagada': false})
      ..set(ref.collection('versoes').doc(), {
        'n': s.versao,
        'song': s.toJson(),
        'por': eu,
        'porNome': nome,
        'em': FieldValue.serverTimestamp(),
        'acao': acao,
        'resumo': resumo,
      });
    _songsNaNuvem.add(s.id);
    _ultimaDaNuvem[s.id] = s.copy();
    final f = b.commit();
    _subindo[s.id] = f;
    f.whenComplete(() {
      if (_subindo[s.id] == f) _subindo.remove(s.id);
    }).ignore();
    _semEsperar(f, Msg.calado('Salvar “${s.title}”'));
  }

  /// Músicas cuja gravação o servidor ainda não confirmou.
  final Map<String, Future<void>> _subindo = {};

  Map<String, dynamic> _apagada() => {
    'apagada': true,
    'apagadaPor': eu,
    'apagadaPorNome': nome,
    'updatedAt': DateTime.now().toIso8601String(),
  };

  Map<String, dynamic> _viva() => {
    'apagada': false,
    'updatedAt': DateTime.now().toIso8601String(),
  };

  /// Excluídos antes de a última mudança subir: o desfazer manda ela também.
  final Set<String> _mudouAntes = {};

  void _onLocalDelete(String kind, String id) {
    if (!ativa) return;
    // a mudança na fila subiria depois da exclusão e traria de volta
    final naFila = kind == 'song' ? _pendSongs.remove(id) : _pendSets.remove(id);
    if (naFila != null) _mudouAntes.add(id);
    final col = kind == 'song' ? 'musicas' : 'repertorios';
    final naNuvem = kind == 'song'
        ? _songsNaNuvem.contains(id)
        : _setsNaNuvem.contains(id);
    if (!naNuvem) return;
    _semEsperar(_g.collection(col).doc(id).update(_apagada()));
  }

  void _onLocalRestore(String kind, String id) {
    if (!ativa) return;
    final song = kind == 'song';
    final naNuvem = (song ? _songsNaNuvem : _setsNaNuvem).contains(id);
    if (_mudouAntes.remove(id) || !naNuvem) {
      song ? _onLocalSong(app.songById(id)!) : _onLocalSetlist(app.setlistById(id)!);
      return;
    }
    _semEsperar(
      _g.collection(song ? 'musicas' : 'repertorios').doc(id).update(_viva()),
    );
  }

  /// Não espera o servidor (offline a escrita fica na fila do Firestore): o
  /// aviso na tela acompanha. Sem [m] só aparece se falhar.
  Future<void> _semEsperar(Future<void> f, [Msg? m]) async {
    unawaited(avisos.acompanhar(f, m));
  }

  // ---------------- da nuvem p/ cá ----------------

  void _onMusicas(QuerySnapshot<Map<String, dynamic>> q) {
    for (final ch in q.docChanges) {
      final d = ch.doc;
      final j = d.data();
      if (j == null) continue;
      _songsNaNuvem.add(d.id);
      if (d.metadata.hasPendingWrites)
        continue; // eco do que este aparelho mandou
      if (j['apagada'] == true) {
        _ultimaDaNuvem.remove(d.id);
        app.removeByCloud(
          'song',
          d.id,
          por: (j['apagadaPorNome'] ?? j['apagadaPor'] ?? '') as String,
        );
        continue;
      }
      final s = Song.fromJson(normFirestore(j));
      _ultimaDaNuvem[d.id] = s.copy();
      app.applyCloudSong(s, forcar: !podeEditarSong(s));
    }
    _tentativas = 0;
    if (!carregou) {
      carregou = true;
      erro = null;
      // grupo meu: o que só existe neste aparelho sobe sozinho
      if (souDonoDoGrupo && songsSoAqui + setsSoAqui > 0) enviarBiblioteca();
      notifyListeners();
    }
  }

  void _onRepertorios(QuerySnapshot<Map<String, dynamic>> q) {
    for (final ch in q.docChanges) {
      final d = ch.doc;
      final j = d.data();
      if (j == null) continue;
      _setsNaNuvem.add(d.id);
      if (d.metadata.hasPendingWrites) continue;
      if (j['apagada'] == true) {
        app.removeByCloud(
          'setlist',
          d.id,
          por: (j['apagadaPorNome'] ?? j['apagadaPor'] ?? '') as String,
        );
        continue;
      }
      final sl = Setlist.fromJson(normFirestore(j));
      app.applyCloudSetlist(sl, forcar: !podeEditarSetlist(sl));
    }
    notifyListeners();
  }

  // ---------------- sugestões ----------------

  /// Pendentes que ESTE usuário pode aceitar/recusar.
  List<Sugestao> get paraDecidir => sugestoes.where((x) {
    if (!x.pendente || x.por == eu) return false;
    final s = app.songById(x.songId);
    return s != null && podeEditarSong(s);
  }).toList();

  List<Sugestao> get minhas => sugestoes.where((x) => x.por == eu).toList();

  static const msgSugestao = Msg(
    'Enviando a sugestão…',
    'Sugestão enviada. O dono da música decide se aceita.',
  );

  Future<void> sugerir(Song proposta, {String nota = ''}) async {
    if (!ativa) return;
    final atual = app.songById(proposta.id);
    await _semEsperar(
      _g.collection('sugestoes').doc().set({
        'songId': proposta.id,
        'titulo': proposta.title,
        'song': proposta.toJson(),
        'base': atual?.versao ?? 0,
        'dono': atual?.dono ?? '',
        'por': eu,
        'porNome': nome,
        'nota': nota,
        'em': FieldValue.serverTimestamp(),
        'status': 'pendente',
      }),
      msgSugestao,
    );
  }

  /// Aceita: a música passa a ser a sugerida (mantendo dono e editores).
  Future<void> aceitar(Sugestao x) async {
    final atual = app.songById(x.songId);
    if (atual == null || !podeEditarSong(atual)) return;
    final nova = x.song.copy()
      ..dono = atual.dono
      ..donoNome = atual.donoNome
      ..editores = List.of(atual.editores)
      ..versao = atual.versao
      ..updatedAt = DateTime.now();
    await avisos.emLote(const Msg('Aceitando…', 'Sugestão aceita'), () {
      app.applyCloudSong(nova, forcar: true);
      _gravarSong(
        nova,
        acao: 'aceitou sugestão de ${x.porNome.isNotEmpty ? x.porNome : x.por}',
      );
      app.touch();
      _decidir(x, 'aceita');
    });
  }

  Future<void> recusar(Sugestao x, {String motivo = ''}) =>
      _decidir(x, 'recusada', motivo: motivo);

  Future<void> _decidir(Sugestao x, String status, {String motivo = ''}) =>
      _semEsperar(
        _g.collection('sugestoes').doc(x.id).update({
          'status': status,
          'decididoPor': eu,
          'decididoPorNome': nome,
          'decididoEm': FieldValue.serverTimestamp(),
          'motivo': motivo,
        }),
        const Msg('Recusando…', 'Sugestão recusada'),
      );

  Future<void> cancelar(Sugestao x) => _semEsperar(
    _g.collection('sugestoes').doc(x.id).update({
      'status': 'cancelada',
      'decididoEm': FieldValue.serverTimestamp(),
    }),
    const Msg('Retirando…', 'Sugestão retirada'),
  );

  // ---------------- versões ----------------

  Future<List<Versao>> versoes(String songId) async {
    if (!ativa) return const [];
    final q = await _g
        .collection('musicas')
        .doc(songId)
        .collection('versoes')
        .orderBy('n', descending: true)
        .limit(100)
        .get();
    return q.docs.map(Versao.fromDoc).toList();
  }

  /// Volta a música p/ uma versão antiga (vira uma versão nova; nada se perde).
  void restaurar(Song atual, Versao v) {
    if (!podeEditarSong(atual)) return;
    final s = v.song.copy()
      ..dono = atual.dono
      ..donoNome = atual.donoNome
      ..editores = List.of(atual.editores)
      ..versao = atual.versao
      ..updatedAt = DateTime.now();
    avisos.emLote(
      Msg('Voltando para a revisão ${v.n}…', '“${s.title}” voltou para a revisão ${v.n}'),
      () {
        app.applyCloudSong(s, forcar: true);
        _gravarSong(s, acao: 'voltou para a versão ${v.n}');
        app.touch();
      },
    );
  }

  // Com a tela apagada/app em segundo plano o Android corta a rede; ao voltar,
  // o Firestore só reconecta depois de uma espera crescente (até ~1 min) e o
  // que mudaram no web demora a aparecer. Volta p/ frente = reconecta já.
  DateTime? _foiProFundo;

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.paused) _foiProFundo = DateTime.now();
    if (s != AppLifecycleState.resumed || user == null) return;
    final fora = _foiProFundo == null ? null : DateTime.now().difference(_foiProFundo!);
    _foiProFundo = null;
    // só se ficou mesmo em segundo plano (não p/ puxar a barra de notificação)
    if (fora == null || fora < const Duration(seconds: 10)) return;
    _db.disableNetwork().then((_) => _db.enableNetwork()).catchError((_) {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _authSub?.cancel();
    _gruposSub?.cancel();
    _liberacaoSub?.cancel();
    _pedidosSub?.cancel();
    for (final s in _subsOutros.values) {
      s.cancel();
    }
    _pararGrupo();
    super.dispose();
  }
}
