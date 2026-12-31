import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../core/avisos.dart';
import '../core/chord_engine.dart';
import '../core/diff.dart';
import '../core/validar.dart';
import '../data/store.dart';
import '../models/song.dart';
import 'cloud_state.dart';

/// Acervo geral: todas as músicas de todo mundo que usa o app.
///
/// Cada documento é UMA versão (arranjo) de uma obra: "Original",
/// "Simplificada", "Versão rcc"... Quem cria a versão é o dono; os outros
/// sugerem. A biblioteca (e o grupo) usa CÓPIAS: puxar copia a versão e
/// guarda de onde veio ([Song.baseId]/[Song.baseRev]) p/ avisar quando ela
/// mudar no acervo.
class AcervoState extends ChangeNotifier {
  final CloudState cloud;
  final AppState app;
  AcervoState(this.cloud, this.app) {
    cloud.addListener(_userMudou);
    // música nova salva: publica já (antes esperava um aviso da nuvem e só
    // aparecia no acervo bem depois)
    app.addListener(_bibliotecaMudou);
  }

  bool _agendado = false;
  void _bibliotecaMudou() {
    if (_agendado) return;
    _agendado = true;
    scheduleMicrotask(() {
      _agendado = false;
      _publicarSozinho();
    });
  }

  /// id da versão -> versão (só as que não foram apagadas)
  final Map<String, Song> musicas = {};
  final Map<String, List<String>> confianca = {};
  final Map<String, String> nomes = {};
  List<Sugestao> sugestoes = [];
  bool carregou = false;
  String? erro;

  final List<StreamSubscription> _subs = [];
  final Map<String, Song> _ultima = {};
  String _quem = '';

  FirebaseFirestore get _db => cloud.db;
  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('acervo');
  String get eu => cloud.eu;
  bool get ligado => cloud.user != null && cloud.liberado == true;

  /// Entrou com o Google mas ainda não foi liberado p/ usar a nuvem.
  bool get esperandoLiberacao => cloud.user != null && cloud.liberado == false;

  String nomeDe(String email) =>
      email == eu ? cloud.nome : (nomes[email] ?? cloud.nomeDe(email));

  // ---------------- liga/desliga com o login ----------------

  void _userMudou() {
    if (cloud.carregou) _publicarSozinho();
    // só liga p/ quem está liberado (as regras negam o resto)
    final quem = ligado ? eu : '';
    if (quem == _quem) return;
    _quem = quem;
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    musicas.clear();
    _ultima.clear();
    sugestoes = [];
    carregou = false;
    if (quem.isEmpty) {
      notifyListeners();
      return;
    }
    _ouvirMusicas(quem);
    _subs.add(_db.collection('confianca').snapshots().listen((q) {
      confianca
        ..clear()
        ..addEntries(q.docs.map((d) => MapEntry(
              d.id,
              ((d.data()['editores'] as List?) ?? const []).cast<String>(),
            )));
      notifyListeners();
    }, onError: _onErro));
    _subs.add(_db.collection('pessoas').snapshots().listen((q) {
      nomes
        ..clear()
        ..addEntries(q.docs.map(
            (d) => MapEntry(d.id, (d.data()['nome'] ?? '') as String)));
      notifyListeners();
    }, onError: _onErro));
    final pend = <String, Sugestao>{}, minhas = <String, Sugestao>{};
    void junta() {
      sugestoes = {...minhas, ...pend}.values.toList()
        ..sort((a, b) => (b.em ?? DateTime(0)).compareTo(a.em ?? DateTime(0)));
      notifyListeners();
    }

    final sug = _db.collection('acervoSugestoes');
    _subs.add(sug.where('status', isEqualTo: 'pendente').snapshots().listen((q) {
      pend
        ..clear()
        ..addEntries(q.docs.map((d) => MapEntry(d.id, Sugestao.fromDoc(d, acervo: true))));
      junta();
    }, onError: _onErro));
    _subs.add(sug.where('por', isEqualTo: eu).snapshots().listen((q) {
      minhas
        ..clear()
        ..addEntries(q.docs.map((d) => MapEntry(d.id, Sugestao.fromDoc(d, acervo: true))));
      junta();
    }, onError: _onErro));
    // meu nome p/ os outros verem no acervo
    _semEsperar(_db.collection('pessoas').doc(eu).set({
      'nome': cloud.nome,
      'visto': FieldValue.serverTimestamp(),
    }));
  }

  /// Lê do cache do aparelho o que já tinha e só pede ao servidor o que mudou
  /// desde então (antes cada abertura lia o acervo inteiro: com muita gente
  /// usando, isso gastava a cota diária do Firebase).
  Future<void> _ouvirMusicas(String quem) async {
    var desde = '';
    final vistos = <String>{}; // vivas e apagadas
    try {
      final cache = await _col.get(const GetOptions(source: Source.cache));
      if (_quem != quem) return;
      for (final d in cache.docs) {
        final j = d.data();
        vistos.add(d.id);
        final u = (j['updatedAt'] ?? '') as String;
        if (u.compareTo(desde) > 0) desde = u;
        if (j['apagada'] == true) continue;
        final s = Song.fromJson(normFirestore(j));
        musicas[s.id] = s;
        _ultima[s.id] = s.copy();
      }
      if (musicas.isNotEmpty) notifyListeners();
    } catch (_) {
      // sem cache (1ª vez, ou cache limpo): lê tudo
    }
    // margem de 2 dias: o updatedAt vem do relógio de cada aparelho
    final corte = DateTime.tryParse(desde)
        ?.subtract(const Duration(days: 2))
        .toIso8601String();
    if (_quem != quem) return;
    _ouvirConsulta(quem, corte, vistos);
  }

  // O aparelho descarta documentos antigos quando a cópia guardada enche: aí
  // "guardado + o que mudou" não é o acervo todo e músicas antigas sumiam da
  // lista. Confere a quantidade com o servidor (1 leitura) e, se falta, lê tudo.
  void _ouvirConsulta(String quem, String? corte, Set<String> vistos) {
    final Query<Map<String, dynamic>> consulta = corte == null
        ? _col
        : _col.where('updatedAt', isGreaterThan: corte);
    var conferiu = corte == null;
    late final StreamSubscription<QuerySnapshot<Map<String, dynamic>>> sub;
    Future<void> conferir() async {
      conferiu = true;
      try {
        final n = (await _col.count().get()).count ?? 0;
        if (_quem != quem || !_subs.contains(sub) || n <= vistos.length) return;
        _subs.remove(sub);
        await sub.cancel();
        if (_quem == quem) _ouvirConsulta(quem, null, vistos);
      } catch (_) {
        conferiu = false; // sem internet: confere na próxima mudança
      }
    }

    // com metadados: sem isto, "o servidor confirmou, nada mudou" não chega
    sub = consulta.snapshots(includeMetadataChanges: true).listen((q) {
      for (final ch in q.docChanges) {
        vistos.add(ch.doc.id);
        final j = ch.doc.data();
        if (j == null) continue;
        // na consulta "o que mudou", sair do filtro não é apagar
        if (j['apagada'] == true ||
            (ch.type == DocumentChangeType.removed && corte == null)) {
          musicas.remove(ch.doc.id);
          continue;
        }
        if (ch.type == DocumentChangeType.removed) continue;
        final s = Song.fromJson(normFirestore(j));
        musicas[s.id] = s;
        if (!ch.doc.metadata.hasPendingWrites) _ultima[s.id] = s.copy();
      }
      carregou = true;
      erro = null;
      _tentativas = 0;
      _publicarSozinho();
      notifyListeners();
      if (!conferiu && !q.metadata.isFromCache) conferir();
    }, onError: _onErro);
    _subs.add(sub);
  }

  int _tentativas = 0;
  Timer? _religar;

  // leitura negada (ex.: regras do servidor publicadas depois de abrir o
  // app) derruba a escuta: religa algumas vezes sozinho
  void _onErro(Object e) {
    final negado = e is FirebaseException && e.code == 'permission-denied';
    erro = negado
        ? 'O servidor negou acesso ao acervo (regras do Firestore desatualizadas?). Tentando de novo...'
        : '$e';
    notifyListeners();
    if (negado && _tentativas < 6 && !(_religar?.isActive ?? false)) {
      _tentativas++;
      _religar = Timer(Duration(seconds: 3 * _tentativas), religar);
    }
  }

  /// Reabre as leituras do acervo (botão "tentar de novo" e ao abrir a tela).
  void religar() {
    if (eu.isEmpty) return;
    _quem = '';
    _userMudou();
  }

  /// O aviso na tela acompanha; sem [m] só aparece se falhar.
  Future<void> _semEsperar(Future<void> f, [Msg? m]) async {
    unawaited(avisos.acompanhar(f, m));
  }

  // ---------------- obras e versões ----------------

  static String obraDe(Song s) => s.obra.isNotEmpty ? s.obra : s.id;

  /// obra -> versões (a mais antiga primeiro: costuma ser a original)
  Map<String, List<Song>> get obras {
    final m = <String, List<Song>>{};
    for (final s in musicas.values) {
      (m[obraDe(s)] ??= []).add(s);
    }
    for (final l in m.values) {
      l.sort((a, b) {
        if (a.id == obraDe(a)) return -1;
        if (b.id == obraDe(b)) return 1;
        return a.nomeVersao.compareTo(b.nomeVersao);
      });
    }
    return m;
  }

  List<Song> versoesDaObra(String obra) => obras[obra] ?? const [];

  /// Minha cópia (nas minhas músicas) de qualquer versão da obra, se houver.
  Song? copiaDaObra(String obra) {
    final ids = {for (final v in versoesDaObra(obra)) v.id};
    return app.songs.where((s) => ids.contains(s.baseId)).firstOrNull;
  }

  static String rotulo(Song s) =>
      s.nomeVersao.isNotEmpty ? s.nomeVersao : 'Original';

  bool podeEditar(Song s) => Permissao.podeEditar(
        eu: eu,
        dono: s.dono,
        editores: s.editores,
        confianca: confianca,
      );

  bool souDono(Song s) => s.dono == eu;

  /// Grava a versão + um retrato no histórico (revisões), no mesmo lote.
  void salvar(Song s, {String? acao, Msg? msg}) {
    if (!ligado) {
      avisos.erro('Não salvei no acervo: entre com o Google primeiro.');
      return;
    }
    final antes = _ultima[s.id];
    final nova = !musicas.containsKey(s.id);
    final out = s.copy()
      ..dono = s.dono.isEmpty ? eu : s.dono
      ..donoNome = s.dono.isEmpty ? cloud.nome : s.donoNome
      ..versao = (antes?.versao ?? s.versao) + 1
      ..por = eu
      ..porNome = cloud.nome
      ..baseId = ''
      ..baseRev = 0
      ..updatedAt = DateTime.now();
    final ref = _col.doc(out.id);
    final b = _db.batch()
      ..set(ref, {...out.toJson(), 'apagada': false})
      ..set(ref.collection('versoes').doc(), {
        'n': out.versao,
        'song': out.toJson(),
        'por': eu,
        'porNome': cloud.nome,
        'em': FieldValue.serverTimestamp(),
        'acao': acao ?? (nova ? 'criou' : 'editou'),
        'resumo': antes == null ? const <String>[] : AppState.resumoMudancas(antes, out),
      });
    musicas[out.id] = out;
    _ultima[out.id] = out.copy();
    notifyListeners();
    _semEsperar(
      b.commit(),
      msg ?? Msg('Salvando “${s.title}”…', '“${s.title}” foi salva no acervo'),
    );
  }

  void apagar(Song s) {
    if (!souDono(s)) return;
    musicas.remove(s.id);
    notifyListeners();
    _semEsperar(_col.doc(s.id).update({
      'apagada': true,
      'apagadaPor': eu,
      'updatedAt': DateTime.now().toIso8601String(),
    }));
  }

  /// A música que [x] repetiria, entre as minhas (biblioteca e acervo).
  Song? minhaRepetida(Song x) => acharRepetida(x, [
    ...app.songs.where((s) => s.dono.isEmpty || s.dono == eu),
    ...musicas.values.where((s) => s.dono == eu),
  ]);

  /// A obra já tem versão com este nome?
  bool temVersaoChamada(String obra, String nome) =>
      versoesDaObra(obra).any((v) => limpo(rotulo(v)) == limpo(nome));

  /// Publica uma música da biblioteca no acervo (vira a "Original" de uma
  /// obra nova, ou uma versão nova de [obra]). A da biblioteca passa a
  /// apontar p/ ela.
  Song publicar(
    Song local, {
    String nomeVersao = '',
    String obra = '',
    Msg? msg,
  }) {
    // a mesma música, minha e idêntica, já está lá: liga a ela em vez de
    // criar outra
    if (obra.isEmpty) {
      final igual = musicas.values
          .where((s) =>
              s.dono == eu && s.obra.isEmpty && mesmoConteudo(s, local))
          .firstOrNull;
      if (igual != null) {
        local
          ..baseId = igual.id
          ..baseRev = igual.versao;
        cloud.atualizarCampos(
            local, {'baseId': igual.id, 'baseRev': igual.versao});
        return igual;
      }
    }
    final id = musicas.containsKey(local.id) || obra.isNotEmpty
        ? ChordEngine.uid()
        : local.id;
    final v = local.copy()
      ..id = id
      ..obra = obra.isEmpty || obra == id ? '' : obra
      ..nomeVersao = nomeVersao
      ..dono = ''
      ..donoNome = ''
      ..editores = []
      ..versao = 0
      ..notes = local.notes
      ..scrollSpeed = 0;
    salvar(v, acao: 'publicou', msg: msg);
    final pub = musicas[id]!;
    local
      ..baseId = id
      ..baseRev = pub.versao;
    cloud.atualizarCampos(local, {'baseId': id, 'baseRev': pub.versao});
    return pub;
  }

  /// Nova versão (arranjo) da mesma obra, a partir de [base], minha.
  Song novaVersao(Song base, String nomeVersao) {
    final v = base.copy()
      ..id = ChordEngine.uid()
      ..obra = obraDe(base)
      ..nomeVersao = nomeVersao
      ..dono = ''
      ..donoNome = ''
      ..editores = []
      ..versao = 0;
    salvar(
      v,
      acao: 'criou a versão "$nomeVersao" a partir de "${rotulo(base)}"',
      msg: Msg('Criando a versão…', 'Versão “$nomeVersao” criada'),
    );
    return musicas[v.id]!;
  }

  // as minhas músicas vão sozinhas p/ o acervo geral (depois que a
  // biblioteca já chegou da nuvem, p/ não publicar antes de saber o que há)
  bool _publicando = false;
  void _publicarSozinho() {
    if (_publicando || !carregou || !cloud.carregou) return;
    final falta = naoPublicadas;
    if (falta.isEmpty) return;
    _publicando = true;
    for (final s in falta) {
      // mesmo id da música: dois aparelhos gravam o mesmo documento. Se ele
      // já está no acervo, só liga a cópia a ele.
      final ja = musicas[s.id];
      if (ja == null) {
        publicar(
          s,
          msg: Msg.calado('“${s.title}” está nas suas músicas, mas não entrou no acervo'),
        );
        continue;
      }
      s
        ..baseId = ja.id
        ..baseRev = ja.versao;
      cloud.atualizarCampos(s, {'baseId': ja.id, 'baseRev': ja.versao});
    }
    _publicando = false;
  }

  /// Músicas da biblioteca que nunca foram publicadas (as minhas).
  List<Song> get naoPublicadas => nuncaPublicadas(app.songs, eu);

  /// Com baseId que ainda não apareceu aqui, foi OUTRO aparelho (ou aba do
  /// site) que acabou de publicar: publicar de novo trocava o baseId, o outro
  /// fazia o mesmo, e a música se multiplicava no acervo.
  static List<Song> nuncaPublicadas(Iterable<Song> songs, String eu) => songs
      .where((s) => s.baseId.isEmpty && (s.dono.isEmpty || s.dono == eu))
      .toList();

  // ---------------- biblioteca/grupo <-> acervo ----------------

  /// Cópia da versão na biblioteca (e no grupo, se ligado). Devolve a cópia.
  Song puxar(Song v) {
    final ja = app.songs.where((s) => s.baseId == v.id).firstOrNull;
    if (ja != null) return ja;
    final c = v.copy()
      ..id = app.songById(v.id) == null ? v.id : ChordEngine.uid()
      ..dono = ''
      ..donoNome = ''
      ..editores = []
      ..versao = 0
      ..por = ''
      ..porNome = ''
      ..baseId = v.id
      ..baseRev = v.versao;
    app.upsertSong(c);
    return c;
  }

  Song? baseDe(Song local) =>
      local.baseId.isEmpty ? null : musicas[local.baseId];

  /// A versão de onde esta veio mudou no acervo depois da cópia.
  bool temNovidade(Song local) {
    final b = baseDe(local);
    return b != null && b.versao > local.baseRev;
  }

  /// Traz o conteúdo da versão do acervo p/ a cópia (mantém dono/grupo).
  void atualizarDoAcervo(Song local) {
    final b = baseDe(local);
    if (b == null) return;
    final c = b.copy()
      ..id = local.id
      ..dono = local.dono
      ..donoNome = local.donoNome
      ..editores = List.of(local.editores)
      ..versao = local.versao
      ..por = local.por
      ..porNome = local.porNome
      ..scrollSpeed = local.scrollSpeed
      ..baseId = b.id
      ..baseRev = b.versao;
    app.upsertSong(c);
  }

  // ---------------- sugestões ----------------

  List<Sugestao> get paraDecidir => sugestoes.where((x) {
        if (!x.pendente || x.por == eu) return false;
        final s = musicas[x.songId];
        return s != null && podeEditar(s);
      }).toList();

  List<Sugestao> get minhas => sugestoes.where((x) => x.por == eu).toList();

  Future<void> sugerir(Song proposta, {String nota = ''}) async {
    final atual = musicas[proposta.id];
    await _semEsperar(_db.collection('acervoSugestoes').doc().set({
      'songId': proposta.id,
      'titulo': '${proposta.title} (${rotulo(atual ?? proposta)})',
      'song': proposta.toJson(),
      'base': atual?.versao ?? 0,
      'dono': atual?.dono ?? '',
      'por': eu,
      'porNome': cloud.nome,
      'nota': nota,
      'em': FieldValue.serverTimestamp(),
      'status': 'pendente',
    }), CloudState.msgSugestao);
  }

  Future<void> aceitar(Sugestao x) async {
    final atual = musicas[x.songId];
    if (atual == null || !podeEditar(atual)) return;
    await avisos.emLote(const Msg('Aceitando…', 'Sugestão aceita'), () {
      salvar(
        x.song.copy()
          ..id = atual.id
          ..obra = atual.obra
          ..nomeVersao = atual.nomeVersao
          ..dono = atual.dono
          ..donoNome = atual.donoNome
          ..editores = List.of(atual.editores)
          ..versao = atual.versao,
        acao: 'aceitou sugestão de ${x.porNome.isNotEmpty ? x.porNome : x.por}',
      );
      _decidir(x, 'aceita');
    });
  }

  Future<void> recusar(Sugestao x, {String motivo = ''}) =>
      _decidir(x, 'recusada', motivo: motivo);

  Future<void> _decidir(Sugestao x, String status, {String motivo = ''}) =>
      _semEsperar(_db.collection('acervoSugestoes').doc(x.id).update({
        'status': status,
        'decididoPor': eu,
        'decididoPorNome': cloud.nome,
        'decididoEm': FieldValue.serverTimestamp(),
        'motivo': motivo,
      }), const Msg('Recusando…', 'Sugestão recusada'));

  Future<void> cancelar(Sugestao x) =>
      _semEsperar(_db.collection('acervoSugestoes').doc(x.id).update({
        'status': 'cancelada',
        'decididoEm': FieldValue.serverTimestamp(),
      }), const Msg('Retirando…', 'Sugestão retirada'));

  // ---------------- revisões e permissões ----------------

  Future<List<Versao>> revisoes(String id) async {
    final q = await _col
        .doc(id)
        .collection('versoes')
        .orderBy('n', descending: true)
        .limit(100)
        .get();
    return q.docs.map(Versao.fromDoc).toList();
  }

  void restaurar(Song atual, Versao v) {
    if (!podeEditar(atual)) return;
    salvar(
      v.song.copy()
        ..id = atual.id
        ..obra = atual.obra
        ..nomeVersao = atual.nomeVersao
        ..dono = atual.dono
        ..donoNome = atual.donoNome
        ..editores = List.of(atual.editores)
        ..versao = atual.versao,
      acao: 'voltou para a revisão ${v.n}',
      msg: Msg('Voltando para a revisão ${v.n}…', '“${atual.title}” voltou para a revisão ${v.n}'),
    );
  }

  Future<void> setEditores(Song s, List<String> emails) async {
    if (!souDono(s)) return;
    s.editores = List.of(emails);
    notifyListeners();
    await _semEsperar(
      _col.doc(s.id).update({'editores': emails}),
      const Msg('Salvando…', 'Salvo'),
    );
  }

  @override
  void dispose() {
    cloud.removeListener(_userMudou);
    app.removeListener(_bibliotecaMudou);
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }
}
