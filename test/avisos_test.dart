// Avisos: toda ação que grava mostra andamento, sucesso ou falha.
import 'dart:async';
import 'package:arion/core/avisos.dart';
import 'package:fake_async/fake_async.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';

const salvar = Msg('Salvando “A”…', '“A” foi salva');
List<(TipoAviso, String)> tela(Avisos a) => [for (final x in a.lista) (x.tipo, x.texto)];

void main() {
  late Avisos a;
  setUp(() => a = Avisos());

  test('gravou: anda e depois confirma no mesmo aviso', () async {
    final c = Completer<void>();
    final r = a.acompanhar(c.future, salvar);
    expect(tela(a), [(TipoAviso.andando, 'Salvando “A”…')]);
    c.complete();
    expect(await r, Resultado.ok);
    expect(tela(a), [(TipoAviso.ok, '“A” foi salva')]);
  });

  test('falhou: diz o que falhou e por quê', () async {
    final r = await a.acompanhar(
      Future.error(FirebaseException(plugin: 'x', code: 'permission-denied')),
      salvar,
    );
    expect(r, Resultado.falhou);
    expect(tela(a), [
      (TipoAviso.erro, 'Salvando “A”: Sem permissão para essa mudança. Ela foi desfeita.'),
    ]);
  });

  test('calado: não mostra nada se deu certo, mas mostra a falha', () async {
    await a.acompanhar(Future.value(), const Msg.calado('Salvar “A”'));
    expect(a.lista, isEmpty);
    await a.acompanhar(
      Future.error(FirebaseException(plugin: 'x', code: 'unavailable')),
      const Msg.calado('Salvar “A”'),
    );
    expect(a.lista.single.tipo, TipoAviso.erro);
    expect(a.lista.single.texto, startsWith('Salvar “A”: Sem conexão'));
  });

  test('o mesmo erro repetido não empilha', () async {
    for (var i = 0; i < 3; i++) {
      a.erro('Deu ruim');
    }
    expect(a.lista.length, 1);
  });

  test('sem resposta: explica que guardou, conta como pendente e confirma depois', () {
    fakeAsync((t) {
      final c = Completer<void>();
      Resultado? r;
      a.acompanhar(c.future, salvar).then((x) => r = x);
      t.elapse(const Duration(seconds: 5));
      expect(a.lista.single.tipo, TipoAviso.andando);
      expect(a.pendentes, 0);
      t.elapse(const Duration(seconds: 2));
      expect(r, Resultado.guardado);
      expect(a.lista.single.tipo, TipoAviso.espera);
      expect(a.lista.single.texto, contains('guardada neste aparelho'));
      expect(a.pendentes, 1);
      c.complete();
      t.flushMicrotasks();
      expect(a.pendentes, 0);
      expect(tela(a), [(TipoAviso.ok, '“A” foi salva')]);
    });
  });

  test('já sem resposta: a próxima gravação avisa logo', () {
    fakeAsync((t) {
      a.acompanhar(Completer<void>().future, const Msg.calado('x'));
      t.elapse(const Duration(seconds: 7));
      a.acompanhar(Completer<void>().future, salvar);
      t.elapse(const Duration(seconds: 1));
      expect(a.lista.single.tipo, TipoAviso.espera);
      expect(a.pendentes, 2);
    });
  });

  test('gravação que falha depois de guardada sai dos pendentes', () {
    fakeAsync((t) {
      final c = Completer<void>();
      a.acompanhar(c.future, salvar);
      t.elapse(const Duration(seconds: 7));
      c.completeError(FirebaseException(plugin: 'x', code: 'permission-denied'));
      t.flushMicrotasks();
      expect(a.pendentes, 0);
      expect(a.lista.single.tipo, TipoAviso.erro);
    });
  });

  test('lote: várias gravações, um aviso só', () async {
    final c1 = Completer<void>(), c2 = Completer<void>();
    final r = a.emLote(salvar, () {
      a.acompanhar(c1.future, const Msg('1…', '1'));
      a.emLote(const Msg('2…', '2'), () => a.acompanhar(c2.future, null));
    });
    expect(tela(a), [(TipoAviso.andando, 'Salvando “A”…')]);
    c1.complete();
    await pumpEventQueue();
    expect(a.lista.single.tipo, TipoAviso.andando);
    c2.complete();
    expect(await r, Resultado.ok);
    expect(tela(a), [(TipoAviso.ok, '“A” foi salva')]);
  });

  test('lote sem nada p/ a nuvem (só neste aparelho): confirma na hora', () {
    a.emLote(salvar, () {});
    expect(tela(a), [(TipoAviso.ok, '“A” foi salva')]);
  });

  test('lote: exceção no meio não deixa o lote aberto', () {
    expect(() => a.emLote(salvar, () => throw StateError('x')), throwsStateError);
    a.acompanhar(Completer<void>().future, salvar);
    expect(a.lista.single.tipo, TipoAviso.andando);
  });

  test('desfazer: fecha o aviso, roda uma vez e o sucesso atrasado não volta', () async {
    var n = 0;
    final c = Completer<void>();
    a.acompanhar(c.future, Msg('Excluindo…', 'Excluída', desfazer: () => n++));
    final x = a.lista.single;
    x.desfazer!();
    expect(x.desfazer, isNull);
    c.complete();
    await pumpEventQueue();
    expect(n, 1);
    expect(a.lista, isEmpty);
  });

  test('trocar de grupo tira o desfazer', () {
    a.emLote(Msg('E…', 'E', desfazer: () {}), () {});
    a.semDesfazer();
    expect(a.lista.single.desfazer, isNull);
  });

  test('executar: mostra que está gerando e some quando não há o que dizer', () async {
    final c = Completer<void>();
    final r = a.executar('Gerando o PDF', () => c.future);
    expect(tela(a), [(TipoAviso.andando, 'Gerando o PDF…')]);
    c.complete();
    expect(await r, isTrue);
    expect(a.lista, isEmpty);
    expect(await a.executar('Gerando o PDF', () => throw StateError('sem fonte')), isFalse);
    expect(a.lista.single.texto, startsWith('Gerando o PDF: Não deu certo'));
  });

  test('muitos avisos: saem os prontos mais velhos, o erro fica', () {
    a.erro('erro');
    for (var i = 0; i < 5; i++) {
      a.ok('$i');
    }
    expect(a.lista.map((x) => x.texto), ['erro', '3', '4']);
  });

  test('o aviso com Desfazer não some antes dos outros prontos', () {
    a.emLote(Msg('…', 'Excluída', desfazer: () {}), () {});
    for (var i = 0; i < 4; i++) {
      a.ok('$i');
    }
    expect(a.lista.map((x) => x.texto), ['Excluída', '2', '3']);
  });
}
