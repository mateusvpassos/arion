// O que é conferido antes de gravar uma música, e a trava contra a mesma
// pessoa ter a mesma música duas vezes. Igual ao validar.ts do arion-web.
import 'dart:convert';
import '../models/song.dart';
import 'search.dart';

class Problemas {
  final String? titulo, tom, bpm, cifra;
  const Problemas({this.titulo, this.tom, this.bpm, this.cifra});

  String? get primeiro => titulo ?? tom ?? bpm ?? cifra;
  bool get vazio => primeiro == null;

  Problemas sem({bool titulo = false, bool tom = false, bool bpm = false}) =>
      Problemas(
        titulo: titulo ? null : this.titulo,
        tom: tom ? null : this.tom,
        bpm: bpm ? null : this.bpm,
        cifra: cifra,
      );
}

final _tom = RegExp(r'^[A-G][#b]?m?$');

/// "em" -> "Em", "F♯m" -> "F#m". O que não é tom volta como veio.
String arrumarTom(String t) {
  final r = t
      .trim()
      .replaceAll('♯', '#')
      .replaceAll('♭', 'b')
      .replaceFirstMapped(RegExp('^[a-g]'), (m) => m[0]!.toUpperCase());
  return _tom.hasMatch(r) ? r : t.trim();
}

Problemas validar(Song s) => Problemas(
  titulo: s.title.trim().isEmpty ? 'Dê um título para a música.' : null,
  tom: _tom.hasMatch(s.key)
      ? null
      : s.key.isEmpty
      ? 'Diga o tom. Por exemplo, G, F#m ou Bb.'
      : '“${s.key}” não é um tom. Use, por exemplo, G, F#m ou Bb.',
  bpm: s.bpm == 0 || (s.bpm >= 20 && s.bpm <= 300)
      ? null
      : 'O BPM vai de 20 a 300.',
  cifra:
      s.sections.any(
        (x) => x.lines.any(
          (l) => l.lyric.trim().isNotEmpty || l.chords.isNotEmpty,
        ),
      )
      ? null
      : 'Coloque a letra ou os acordes antes de salvar.',
);

/// "A Paz!" = "a paz": sem acento, pontuação nem espaço sobrando.
String limpo(String t) => SongSearch.fold(
  t,
).replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();

/// Mesmo título e mesmo artista. Sem artista em uma delas, vale o título.
bool mesmaMusica(Song a, Song b) {
  if (limpo(a.title) != limpo(b.title)) return false;
  final x = limpo(a.artist), y = limpo(b.artist);
  return x.isEmpty || y.isEmpty || x == y;
}

/// Igual em tudo que o músico vê.
bool mesmoConteudo(Song a, Song b) => _conteudo(a) == _conteudo(b);
String _conteudo(Song s) => jsonEncode([
  s.title, s.artist, s.key, s.capo, s.bpm, s.notes, s.tags, s.tempos, //
  s.momentos, s.nomeVersao, s.editores,
  s.sections.map((x) => x.toJson()).toList(),
]);

/// A música que [x] repetiria, entre as [minhas]. A cópia da biblioteca e a do
/// acervo ligadas entre si contam como uma só.
Song? acharRepetida(Song x, Iterable<Song> minhas) {
  final ligadas = {x.id, x.baseId}..remove('');
  return minhas
      .where(
        (s) =>
            !ligadas.contains(s.id) &&
            !ligadas.contains(s.baseId) &&
            s.obra.isEmpty &&
            mesmaMusica(s, x),
      )
      .firstOrNull;
}
