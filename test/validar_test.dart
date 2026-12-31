import 'package:arion/cloud/acervo.dart';
import 'package:arion/cloud/cloud_state.dart';
import 'package:arion/core/chord_engine.dart';
import 'package:arion/core/validar.dart';
import 'package:arion/data/store.dart';
import 'package:arion/models/song.dart';
import 'package:arion/ui/song_edit_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

Song _s(String id, String titulo, {String artista = '', String tom = 'G'}) =>
    Song(
      id: id,
      title: titulo,
      artist: artista,
      key: tom,
      sections: ChordEngine.importText('G\nletra'),
    );

Future<void> _abrir(WidgetTester t, AppState st, SongEditPage p) async {
  await t.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: st),
        ChangeNotifierProvider(create: (_) => CloudState(st)),
        ChangeNotifierProvider(
          create: (c) => AcervoState(c.read<CloudState>(), st),
        ),
      ],
      child: MaterialApp(
        home: Builder(
          builder: (c) => TextButton(
            onPressed: () =>
                Navigator.push(c, MaterialPageRoute(builder: (_) => p)),
            child: const Text('abrir'),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('abrir'));
  await t.pumpAndSettle();
}

Future<void> _salvar(WidgetTester t) async {
  await t.tap(find.text('Salvar'));
  await t.pumpAndSettle();
}

void main() {
  test('tom', () {
    expect(arrumarTom(' em '), 'Em');
    expect(arrumarTom('f♯m'), 'F#m');
    expect(arrumarTom('q'), 'q');
    for (final k in ['A', 'Bm', 'F#m', 'Bb', 'Gm']) {
      expect(validar(_s('a', 'x', tom: k)).vazio, isTrue, reason: k);
    }
    for (final k in ['', 'q', 'H', 'Em7']) {
      expect(validar(_s('a', 'x', tom: k)).tom, isNotNull, reason: k);
    }
  });

  test('título, BPM e cifra vazia', () {
    expect(validar(_s('a', ' ')).titulo, isNotNull);
    expect(validar(_s('a', 'x')..bpm = 5).bpm, isNotNull);
    expect(validar(_s('a', 'x')..bpm = 301).bpm, isNotNull);
    expect(validar(_s('a', 'x')..bpm = 90).vazio, isTrue);
    expect(validar(Song(id: 'a', title: 'x')).cifra, isNotNull);
  });

  test('repetida: título e artista, sem contar a própria nem versões', () {
    final paz = _s('1', 'A Paz', artista: 'Roupa Nova');
    expect(acharRepetida(_s('2', 'a  páz!'), [paz]), paz);
    expect(
      acharRepetida(_s('2', 'A Paz', artista: 'Gilberto Gil'), [paz]),
      isNull,
    );
    expect(acharRepetida(_s('1', 'A Paz'), [paz]), isNull);
    expect(acharRepetida(_s('2', 'A Paz')..baseId = '1', [paz]), isNull);
    expect(acharRepetida(_s('2', 'A Paz'), [paz..obra = 'o']), isNull);
  });

  test('duplicar de novo numera', () {
    final st = AppState()..songs.add(_s('1', 'A Paz'));
    st.duplicateSong(st.songById('1')!);
    st.duplicateSong(st.songById('1')!);
    expect(st.songs.map((s) => s.title).toSet(), {
      'A Paz',
      'A Paz (cópia)',
      'A Paz (cópia 2)',
    });
  });

  testWidgets('tom inválido não salva; corrigido salva', (t) async {
    final st = AppState();
    await _abrir(
      t,
      st,
      SongEditPage(songId: 'n', novo: _s('n', 'Nova', tom: 'q')),
    );
    await _salvar(t);
    expect(st.songs, isEmpty);
    expect(find.textContaining('não é um tom'), findsWidgets);
    await t.enterText(find.widgetWithText(TextField, 'q'), 'em');
    await t.pump(const Duration(seconds: 10));
    await t.pumpAndSettle();
    expect(find.textContaining('não é um tom'), findsNothing);
    await _salvar(t);
    expect(st.songById('n')?.key, 'Em');
  });

  testWidgets('repetida não salva e Voltar mantém o editor', (t) async {
    final st = AppState()..songs.add(_s('1', 'A Paz'));
    await _abrir(t, st, SongEditPage(songId: 'n', novo: _s('n', 'a paz')));
    await _salvar(t);
    expect(find.text('Você já tem esta música'), findsOneWidget);
    await t.tap(find.text('Voltar'));
    await t.pumpAndSettle();
    expect(st.songs.length, 1);
    expect(find.text('a paz'), findsOneWidget);
  });

  testWidgets('quem já tem duas iguais segue editando', (t) async {
    final st = AppState()..songs.addAll([_s('1', 'A Paz'), _s('2', 'A Paz')]);
    await _abrir(t, st, const SongEditPage(songId: '2'));
    await t.enterText(find.widgetWithText(TextField, 'G').first, 'A');
    await _salvar(t);
    expect(st.songById('2')!.key, 'A');
  });
}
