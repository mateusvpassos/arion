// Linhas de acorde escritas "fora do padrão": antes um único item estranho
// fazia a linha inteira virar letra.
import 'package:flutter_test/flutter_test.dart';
import 'package:arion/core/chord_engine.dart';
import 'package:arion/models/song.dart';

const letra = 'Letra qualquer aqui embaixo de tudo';

String _acordes(SongLine l) => l.chords.map((c) => '${c.sym}@${c.idx}').join(' ');

void main() {
  group('linha de acordes fora do padrão', () {
    const casos = {
      // pontuação
      'C, G, Am': 'C@0 G@3 Am@6',
      'C  G*  Am.': 'C@0 G@3 Am@7',
      'C  G  Am  :': 'C@0 G@3 Am@6',
      'C  G  …': 'C@0 G@3',
      // grudados por traço, barra ou seta
      'C-G-Am': 'C@0 G@2 Am@4',
      'C–G–Am': 'C@0 G@2 Am@4',
      '|C|G|Am|': 'C@1 G@3 Am@5',
      'C  →  G': 'C@0 G@6',
      // parênteses
      'C  (G)  Am': 'C@0 G@4 Am@8',
      '( C  G  Am )': 'C@2 G@5 Am@8',
      // repetição por extenso
      'C  G  2 vezes': 'C@0 G@3 2x@6',
      'C  G  (2 vezes)': 'C@0 G@3 (2x)@6',
      'C  G  ( 2x )': 'C@0 G@3 (2x)@6',
      'C  G  |2x|': 'C@0 G@3 |@6 2x@7 |@9',
      // grafias
      'F♯m  B♭  C': 'F#m@0 Bb@5 C@9',
      'CMaj7  GMAJ7': 'Cmaj7@0 Gmaj7@7',
      'CΔ7  F△': 'C7M@0 F7M@5',
      'Bm7/5b  E7/9b': 'Bm7/5b@0 E7/9b@8',
      // minúsculo
      'c  g  am': 'C@0 G@3 Am@6',
      'C  g  Am': 'C@0 G@3 Am@6',
      'C/e  G': 'C/E@0 G@5',
      'f#m7': 'F#m7@0',
    };
    casos.forEach((linha, esperado) {
      test(linha, () {
        final l = ChordEngine.importText('$linha\n$letra').single.lines.single;
        expect(l.lyric, letra);
        expect(_acordes(l), esperado);
      });
    });
  });

  group('letra continua letra', () {
    for (final l in [
      'e a', 'E a', 'A, e', 'Em a', 'a', 'e', 'em', 'g', 'bb', 'E, a', 'A - e', 'a a a e',
      'D. Maria', 'É a fé', 'A paz, a fé', 'Dai a César', '24 vezes', 'Glória (2 vezes)',
      'Passagem', 'Tag',
    ]) {
      test(l, () {
        final secs = ChordEngine.importText('$l\n$letra');
        expect(secs.single.name, '');
        expect(secs.single.lines.map((x) => x.lyric), [l, letra]);
        expect(secs.single.lines.every((x) => x.chords.isEmpty), isTrue);
        expect(ChordEngine.repairChordLines([Section('', [SongLine(l, []), SongLine(letra, [])])]), 0);
      });
    }
  });

  group('cabeçalho com acordes na mesma linha', () {
    const casos = {
      'Intro 2x: C G': 'Intro 2x|C@0 G@2',
      '(Intro) C G': 'Intro|C@0 G@2',
      'Passagem: C G': 'Passagem|C@0 G@2',
      'Tag: C G': 'Tag|C@0 G@2',
      'Instrumental: C, G': 'Instrumental|C@0 G@3',
      'Intro - C G': 'Intro|C@0 G@2',
    };
    casos.forEach((linha, esperado) {
      test(linha, () {
        final s = ChordEngine.importText('$linha\n\n$letra').first;
        expect('${s.name}|${_acordes(s.lines.first)}', esperado);
      });
    });
    test('"Refrão 2x" sozinho é cabeçalho', () {
      expect(ChordEngine.importText('Refrão 2x\nC\n$letra').single.name, 'Refrão 2x');
    });
    test('"(Refrão)" sozinho manda repetir, não abre parte vazia', () {
      expect(ChordEngine.importText('$letra\n(Refrão)').single.lines.last.lyric, '(Refrão)');
    });
  });

  group('linha em branco entre o acorde e a letra', () {
    String dump(String t) => ChordEngine.importText(t)
        .expand((s) => s.lines)
        .map((l) => '${l.lyric}<${_acordes(l)}>')
        .join('/');
    test('texto todo com espaço duplo', () {
      expect(dump('C    G\n\nOlá mundo\n\nD    A\n\nOutra linha'),
          'Olá mundo<C@0 G@5>/Outra linha<D@0 A@5>');
    });
    test('só entre acorde e letra', () {
      expect(dump('C    G\n\nOlá mundo\nD    A\n\nOutra linha'),
          'Olá mundo<C@0 G@5>/Outra linha<D@0 A@5>');
    });
    test('introdução separada da letra continua separada', () {
      expect(dump('C  G\n\nPrimeira linha\nSegunda linha'),
          '   <C@0 G@3>/<>/Primeira linha<>/Segunda linha<>');
      expect(dump('C  G\n\nD\nPrimeira linha\nA\nSegunda linha'), contains('Primeira linha<D@0>'));
    });
  });

  group('arrumarAcorde (o que a pessoa digita no +)', () {
    const casos = {
      'am7': 'Am7', 'f#m7/c#': 'F#m7/C#', 'F♯m': 'F#m', 'CMaj7': 'Cmaj7', ' G ': 'G',
      'bb': 'Bb', 'D7/9': 'D7/9', 'sol': 'sol', '(2x)': '(2x)',
    };
    casos.forEach((de, para) => test(de, () => expect(ChordEngine.arrumarAcorde(de), para)));
  });

  test('[am7] no meio da letra vira Am7 e transpõe', () {
    final l = ChordEngine.importText('[am7]Olá [F♯m]mundo').single.lines.single;
    expect(l.lyric, 'Olá mundo');
    expect(_acordes(l), 'Am7@0 F#m@4');
  });

  test('ida e volta pelo modo texto não perde a linha', () {
    final secs = [Section('', [SongLine('Santo é o Senhor', [Chord('C', 0), Chord('am7', 10)])])];
    final l = ChordEngine.importText(ChordEngine.cifraEmCima(secs)).single.lines.single;
    expect(_acordes(l), 'C@0 Am7@10');
  });

  test('música já salva com a linha virada em letra é consertada', () {
    final secs = [Section('', [SongLine('C, G, Am', []), SongLine(letra, [])])];
    expect(ChordEngine.repairChordLines(secs), 1);
    expect(_acordes(secs.single.lines.single), 'C@0 G@3 Am@6');
  });
}
