// Excluir com "Desfazer", e um aviso para cada ação que grava.
import 'package:arion/cloud/cloud_state.dart';
import 'package:arion/core/avisos.dart';
import 'package:arion/data/store.dart';
import 'package:arion/models/song.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

const eu = 'ana@x.com';

/// Como o Android: o lote demora e uma gravação feita depois pode passar na
/// frente.
class _BancoLento extends FakeFirebaseFirestore {
  @override
  WriteBatch batch() => _LoteLento(super.batch());
}

class _LoteLento implements WriteBatch {
  final WriteBatch b;
  _LoteLento(this.b);
  @override
  Future<void> commit() =>
      Future.delayed(const Duration(milliseconds: 50), b.commit);
  @override
  void delete(DocumentReference d) => b.delete(d);
  @override
  void set<T>(DocumentReference<T> d, T data, [SetOptions? o]) =>
      b.set(d, data, o);
  @override
  void update<T>(DocumentReference<T> d, T data) => b.update(d, data);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => avisos
    ..lista.clear()
    ..pendentes = 0);

  AppState biblioteca() => AppState()
    ..songs.addAll([
      Song(id: 'a', title: 'A Paz'),
      Song(id: 'b', title: 'Santo'),
      Song(id: 'c', title: 'Glória'),
    ])
    ..setlists.addAll([
      Setlist(id: 'r', name: 'Missa', songIds: ['a', 'b', 'c']),
      Setlist(id: 's', name: 'Ensaio', songIds: ['c']),
    ]);

  group('sem conta (só neste aparelho)', () {
    test('desfazer devolve a música no lugar, com os repertórios', () {
      final st = biblioteca();
      CloudState(st).excluirMusica(st.songById('b')!);
      expect(st.songs.map((s) => s.id), ['a', 'c']);
      expect(st.setlistById('r')!.songIds, ['a', 'c']);
      expect(avisos.lista.single.texto, '“Santo” foi excluída');

      avisos.lista.single.desfazer!();
      expect(st.songs.map((s) => s.id), ['a', 'b', 'c']);
      expect(st.setlistById('r')!.songIds, ['a', 'b', 'c']);
      expect(st.setlistById('s')!.songIds, ['c']);
      expect(st.deleted, isEmpty);
      expect(st.audit.first.action, 'restaurou');
      expect(avisos.lista.single.texto, '“Santo” está de volta');
    });

    test('desfazer devolve o repertório no lugar', () {
      final st = biblioteca();
      CloudState(st).excluirRepertorio(st.setlistById('r')!);
      expect(st.setlists.map((s) => s.id), ['s']);
      avisos.lista.single.desfazer!();
      expect(st.setlists.map((s) => s.id), ['r', 's']);
      expect(st.deleted, isEmpty);
    });

    test('desfazer vence a exclusão que já foi no backup', () {
      final st = biblioteca();
      final outro = biblioteca();
      CloudState(st).excluirMusica(st.songById('b')!);
      outro.importJson(st.exportJson());
      expect(outro.songById('b'), isNull);
      avisos.lista.single.desfazer!();
      outro.importJson(st.exportJson());
      expect(outro.songById('b'), isNotNull);
    });
  });

  test('ligar ao acervo logo depois de criar espera a música subir', () async {
    final db = _BancoLento();
    await db.doc('grupos/g').set({'nome': 'G', 'dono': eu, 'membros': [eu]});
    final st = AppState();
    final c = CloudState(st, banco: db)
      ..user = MockUser(email: eu, displayName: 'Ana');
    await c.init();
    c.escolherGrupo(Grupo('g', 'G', eu, [eu]));
    await pumpEventQueue();
    final s = Song(id: 'n', title: 'Nova');
    c.acao(const Msg('Salvando…', 'Salva'), () => st.upsertSong(s));
    await c.atualizarCampos(s, {'baseId': 'n', 'baseRev': 1});
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect((await db.doc('grupos/g/musicas/n').get()).data()?['baseId'], 'n');
    expect(avisos.lista.where((a) => a.tipo == TipoAviso.erro), isEmpty);
  });

  group('com a nuvem', () {
    late FakeFirebaseFirestore db;
    late AppState st;
    late CloudState c;
    final g = Grupo('g', 'Grupo', eu, [eu]);

    Future<Map<String, dynamic>?> doc(String col, String id) async =>
        (await db.doc('grupos/g/$col/$id').get()).data();

    setUp(() async {
      db = FakeFirebaseFirestore();
      await db.doc('grupos/g').set({'nome': 'Grupo', 'dono': eu, 'membros': [eu]});
      st = biblioteca();
      c = CloudState(st, banco: db)..user = MockUser(email: eu, displayName: 'Ana');
      await c.init();
      c.escolherGrupo(g);
      await pumpEventQueue();
      await c.enviarBiblioteca();
      await pumpEventQueue();
      avisos.lista.clear();
    });

    test('excluir marca na nuvem e desfazer desmarca', () async {
      expect((await doc('musicas', 'b'))!['apagada'], false);
      c.excluirMusica(st.songById('b')!);
      expect(avisos.lista.single.tipo, TipoAviso.andando);
      await pumpEventQueue();
      expect(avisos.lista.single.tipo, TipoAviso.ok);
      expect((await doc('musicas', 'b'))!['apagada'], true);
      expect(st.songById('b'), isNull);

      avisos.lista.single.desfazer!();
      await pumpEventQueue();
      expect((await doc('musicas', 'b'))!['apagada'], false);
      expect(st.songById('b')?.title, 'Santo');
      expect(avisos.lista.single.texto, '“Santo” está de volta');
    });

    test('repertório: excluir e desfazer', () async {
      c.excluirRepertorio(st.setlistById('r')!);
      await pumpEventQueue();
      expect((await doc('repertorios', 'r'))!['apagada'], true);
      avisos.lista.single.desfazer!();
      await pumpEventQueue();
      expect((await doc('repertorios', 'r'))!['apagada'], false);
      expect(st.setlistById('r')!.songIds, ['a', 'b', 'c']);
    });

    test('mudou o capo e excluiu em seguida: não ressuscita', () async {
      st.upsertSong(st.songById('b')!..capo = 2); // espera 1,5 s p/ subir
      c.excluirMusica(st.songById('b')!);
      await Future<void>.delayed(const Duration(milliseconds: 1700));
      expect((await doc('musicas', 'b'))!['apagada'], true);
    });

    test('mudança que ainda não tinha subido volta junto no desfazer', () async {
      st.upsertSong(st.songById('b')!..capo = 2);
      c.excluirMusica(st.songById('b')!);
      await pumpEventQueue();
      avisos.lista.single.desfazer!();
      await pumpEventQueue();
      final j = (await doc('musicas', 'b'))!;
      expect((j['apagada'], j['capo']), (false, 2));
      expect(st.songById('b')!.capo, 2);
    });

    test('salvar sobe na hora e o aviso confirma', () async {
      final r = c.acao(const Msg('Salvando…', 'Salva'), () {
        st.upsertSong(st.songById('a')!..title = 'A Paz nova');
      });
      expect(avisos.lista.single.tipo, TipoAviso.andando);
      expect(await r, Resultado.ok);
      expect((await doc('musicas', 'a'))!['title'], 'A Paz nova');
    });

    test('falha ao gravar aparece na tela com o nome da ação', () async {
      await db.doc('grupos/g/musicas/b').delete();
      await c.setEditoresSong(st.songById('b')!, ['x@x.com']);
      await pumpEventQueue();
      expect(avisos.lista.single.tipo, TipoAviso.erro);
      expect(avisos.lista.single.texto, startsWith('Salvando: '));
    });

    test('trocar de grupo tira o desfazer', () async {
      c.excluirMusica(st.songById('b')!);
      await pumpEventQueue();
      c.escolherGrupo(Grupo('h', 'Outro', eu, [eu]));
      expect(avisos.lista.single.desfazer, isNull);
    });

    test('adicionar várias ao grupo: um aviso só', () async {
      final h = Grupo('h', 'Outro', eu, [eu]);
      await c.adicionarAoGrupo(h, [Song(id: 'x', title: 'X'), Song(id: 'y', title: 'Y')], {});
      expect(avisos.lista.map((a) => a.texto), ['2 música(s) no grupo']);
      expect((await db.collection('grupos/h/musicas').get()).size, 2);
    });

    test('apagar grupo e desfazer', () async {
      await db.doc('grupos/h').set({'nome': 'Outro', 'dono': eu, 'membros': [eu]});
      await c.apagarGrupo(Grupo('h', 'Outro', eu, [eu]));
      await pumpEventQueue();
      expect((await db.doc('grupos/h').get()).data()!['apagado'], true);
      avisos.lista.single.desfazer!();
      await pumpEventQueue();
      expect((await db.doc('grupos/h').get()).data()!['apagado'], false);
    });
  });
}
