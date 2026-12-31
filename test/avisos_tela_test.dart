// O aviso aparece por cima de qualquer tela, some sozinho e tem Desfazer.
import 'package:arion/cloud/acervo.dart';
import 'package:arion/cloud/cloud_state.dart';
import 'package:arion/core/avisos.dart';
import 'package:arion/core/chord_engine.dart';
import 'package:arion/data/store.dart';
import 'package:arion/live/live_session.dart';
import 'package:arion/main.dart';
import 'package:arion/models/song.dart';
import 'package:arion/ui/minhas_page.dart';
import 'package:arion/ui/setlist_page.dart';
import 'package:arion/ui/song_edit_page.dart';
import 'package:arion/ui/widgets/avisos_tela.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

Widget _tela(Widget w) => MaterialApp(
  builder: (_, child) => AvisosTela(child: child!),
  home: w,
);

Widget _app(AppState st, Widget page) => MultiProvider(
  providers: [
    ChangeNotifierProvider.value(value: st),
    ChangeNotifierProvider(create: (_) => LiveSession(st)),
    ChangeNotifierProvider(create: (_) => CloudState(st)),
    ChangeNotifierProvider(create: (c) => AcervoState(c.read<CloudState>(), st)),
  ],
  child: _tela(page),
);

void main() {
  setUp(() => avisos
    ..lista.clear()
    ..pendentes = 0);

  testWidgets('sucesso some sozinho; com desfazer fica mais tempo', (t) async {
    await t.pumpWidget(_tela(const Scaffold()));
    avisos.ok('Salva');
    avisos.emLote(Msg('…', 'Excluída', desfazer: () {}), () {});
    await t.pump();
    expect(find.text('Salva'), findsOneWidget);
    expect(find.text('Excluída'), findsOneWidget);
    await t.pump(const Duration(seconds: 4));
    expect(find.text('Salva'), findsNothing);
    expect(find.text('Excluída'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
    expect(find.text('Excluída'), findsNothing);
  });

  testWidgets('erro fica até fechar', (t) async {
    await t.pumpWidget(_tela(const Scaffold()));
    avisos.erro('Deu ruim');
    await t.pump(const Duration(minutes: 2));
    expect(find.text('Deu ruim'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('Fechar aviso'));
    await t.pump();
    expect(find.text('Deu ruim'), findsNothing);
  });

  testWidgets('o app de verdade desenha os avisos por cima das telas', (t) async {
    final st = AppState();
    final c = CloudState(st);
    await t.pumpWidget(MyApp(state: st, live: LiveSession(st), cloud: c, acervo: AcervoState(c, st)));
    avisos.erro('Deu ruim');
    await t.pump();
    expect(find.text('Deu ruim'), findsOneWidget);
  });

  testWidgets('excluir pelo menu avisa e o Desfazer traz de volta', (t) async {
    final st = AppState()..songs.add(Song(id: 'a', title: 'Santo'));
    await t.pumpWidget(_app(st, const MinhasMusicasPage()));
    await t.tap(find.byType(PopupMenuButton<String>).last);
    await t.pumpAndSettle();
    await t.tap(find.text('Excluir'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, 'Excluir'));
    await t.pumpAndSettle();
    expect(st.songs, isEmpty);
    expect(find.text('“Santo” foi excluída'), findsOneWidget);
    await t.tap(find.text('Desfazer'));
    await t.pumpAndSettle();
    expect(st.songs.single.title, 'Santo');
    expect(find.text('“Santo” está de volta'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('tirar do repertório tem Desfazer, no mesmo lugar', (t) async {
    final st = AppState()
      ..songs.addAll([Song(id: 'a', title: 'A Paz'), Song(id: 'b', title: 'Santo')])
      ..setlists.add(Setlist(id: 'r', name: 'Missa', songIds: ['a', 'b']));
    await t.pumpWidget(_app(st, const SetlistPage(setlistId: 'r')));
    await t.tap(find.byIcon(Icons.remove_circle_outline).first);
    await t.pump();
    expect(st.setlistById('r')!.songIds, ['b']);
    await t.tap(find.text('Desfazer'));
    await t.pump();
    expect(st.setlistById('r')!.songIds, ['a', 'b']);
    await t.pump(const Duration(seconds: 9));
  });

  testWidgets('salvar no editor confirma', (t) async {
    final st = AppState();
    final nova = Song(id: 'n', title: 'Ave', sections: ChordEngine.importText('G\nAve'));
    await t.pumpWidget(_app(st, SongEditPage(songId: 'n', novo: nova)));
    await t.pumpAndSettle();
    await t.enterText(find.widgetWithText(TextField, 'Ave').first, 'Ave Maria');
    await t.tap(find.text('Salvar'));
    await t.pumpAndSettle();
    expect(st.songById('n')?.title, 'Ave Maria');
    expect(find.text('“Ave Maria” foi salva'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('mudança guardada sem internet aparece na tela inicial', (t) async {
    final st = AppState();
    await t.pumpWidget(_app(st, const Scaffold(body: SemRespostaNuvem())));
    expect(find.byIcon(Icons.cloud_off_outlined), findsNothing);
    avisos
      ..pendentes = 2
      ..semDesfazer();
    await t.pump();
    expect(find.textContaining('2 mudanças guardadas'), findsOneWidget);
  });
}
