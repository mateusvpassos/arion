// Avisos na tela: toda ação que grava, apaga ou gera arquivo mostra que está
// andando, que deu certo ou que falhou (igual ao src/avisos.ts do arion-web).
// Quem desenha é ui/widgets/avisos_tela.dart, por cima de qualquer tela.
import 'dart:async';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

enum TipoAviso { andando, ok, espera, erro }

/// guardado = a nuvem não respondeu; o Firestore guardou e manda depois.
enum Resultado { ok, guardado, falhou }

/// O que mostrar enquanto grava e depois. calado = só avisa se falhar.
class Msg {
  final String fazendo, feito;
  final VoidCallback? desfazer;
  final bool calado;
  const Msg(this.fazendo, this.feito, {this.desfazer}) : calado = false;
  const Msg.calado(this.fazendo) : feito = '', desfazer = null, calado = true;

  String get oque => fazendo.replaceFirst(RegExp(r'…$'), '');
}

class Aviso {
  TipoAviso tipo;
  String texto;
  VoidCallback? desfazer;
  Aviso(this.tipo, this.texto);
}

final avisos = Avisos();

class Avisos extends ChangeNotifier {
  final List<Aviso> lista = [];

  /// Gravações que a nuvem ainda não confirmou (sem internet).
  int pendentes = 0;

  static const _demora = Duration(seconds: 6);
  static const _demoraFora = Duration(milliseconds: 600);
  static const _guardada =
      'A nuvem ainda não respondeu. A mudança está guardada neste aparelho e '
      'vai sozinha quando a conexão voltar.';

  void ok(String texto) => _mostrar(Aviso(TipoAviso.ok, texto));

  void erro(String texto) {
    // o mesmo erro repetido não empilha
    if (lista.any((a) => a.tipo == TipoAviso.erro && a.texto == texto)) return;
    _mostrar(Aviso(TipoAviso.erro, texto));
  }

  void fechar(Aviso a) {
    if (lista.remove(a)) notifyListeners();
  }

  /// Trocou de grupo: desfazer mexeria no grupo errado.
  void semDesfazer() {
    for (final a in lista) {
      a.desfazer = null;
    }
    notifyListeners();
  }

  void _mostrar(Aviso a, [TipoAviso? tipo, String? texto]) {
    a
      ..tipo = tipo ?? a.tipo
      ..texto = texto ?? a.texto;
    if (!lista.contains(a)) lista.add(a);
    // muitos de uma vez cobririam a tela: saem os prontos mais velhos
    while (lista.length > 3) {
      final prontos = lista.where((x) => x.tipo == TipoAviso.ok && x != a);
      final velho =
          prontos.where((x) => x.desfazer == null).firstOrNull ??
          prontos.firstOrNull;
      if (velho == null) break;
      lista.remove(velho);
    }
    notifyListeners();
  }

  static String textoErro(Object e) {
    if (e is FirebaseException) {
      switch (e.code) {
        case 'permission-denied':
          return 'Sem permissão para essa mudança. Ela foi desfeita.';
        case 'unavailable':
          return 'Sem conexão com a nuvem. Confira a internet e tente de novo.';
        case 'resource-exhausted':
          return 'A nuvem do Arion chegou ao limite de uso de hoje. Tente mais tarde.';
      }
      return 'Não deu certo: ${e.message ?? e.code}';
    }
    return 'Não deu certo: $e';
  }

  // várias gravações de uma ação só (importar, excluir...) = um aviso só
  List<Future<void>>? _lote;

  /// Mostra o andamento de uma gravação. Nunca rejeita.
  Future<Resultado> acompanhar(Future<void> f, Msg? m) {
    final lote = _lote;
    if (lote != null) {
      lote.add(f);
      return f.then((_) => Resultado.ok, onError: (_) => Resultado.falhou);
    }
    final mostra = m != null && !m.calado;
    final a = Aviso(TipoAviso.andando, m?.fazendo ?? '');
    var desfeito = false;
    if (mostra) {
      a.desfazer = _umaVez(a, m.desfazer, () => desfeito = true);
      _mostrar(a);
    }
    final pronto = Completer<Resultado>();
    var contado = false;
    final demora = Timer(pendentes > 0 ? _demoraFora : _demora, () {
      contado = true;
      pendentes++;
      if (mostra && !desfeito) {
        _mostrar(a, TipoAviso.espera, _guardada);
      } else {
        notifyListeners();
      }
      pronto.complete(Resultado.guardado);
    });
    void acabou(Resultado r) {
      demora.cancel();
      if (contado) {
        pendentes--;
        notifyListeners();
      }
      if (!pronto.isCompleted) pronto.complete(r);
    }

    f.then(
      (_) {
        if (mostra && !desfeito) _mostrar(a, TipoAviso.ok, m.feito);
        acabou(Resultado.ok);
      },
      onError: (Object e) {
        debugPrint('Arion: $e');
        fechar(a);
        erro('${m == null ? '' : '${m.oque}: '}${textoErro(e)}');
        acabou(Resultado.falhou);
      },
    );
    return pronto.future;
  }

  VoidCallback? _umaVez(Aviso a, VoidCallback? f, VoidCallback antes) =>
      f == null
      ? null
      : () {
          a.desfazer = null;
          antes();
          fechar(a);
          f();
        };

  /// Junta tudo que [f] gravar num aviso só. Se nada foi p/ a nuvem (sem
  /// conta), a mudança já está salva no aparelho: confirma na hora.
  Future<Resultado> emLote(Msg m, VoidCallback f) {
    if (_lote != null) {
      f();
      return Future.value(Resultado.ok);
    }
    final l = <Future<void>>[];
    _lote = l;
    try {
      f();
    } finally {
      _lote = null;
    }
    if (l.isNotEmpty) return acompanhar(Future.wait(l), m);
    if (!m.calado) {
      final a = Aviso(TipoAviso.ok, m.feito);
      a.desfazer = _umaVez(a, m.desfazer, () {});
      _mostrar(a);
    }
    return Future.value(Resultado.ok);
  }

  /// Trabalho feito aqui mesmo (gerar arquivo): mostra que está andando; quando
  /// termina, a janela de imprimir/compartilhar já é o sinal.
  Future<bool> executar(String oque, Future<void> Function() f) async {
    final a = Aviso(TipoAviso.andando, '$oque…');
    _mostrar(a);
    // deixa a tela desenhar o aviso antes de um trabalho que a trava
    await Future<void>.delayed(const Duration(milliseconds: 30));
    try {
      await f();
      return true;
    } catch (e) {
      debugPrint('Arion: $e');
      erro('$oque: ${textoErro(e)}');
      return false;
    } finally {
      fechar(a);
    }
  }
}
