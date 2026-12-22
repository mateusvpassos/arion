// chord_engine.dart — núcleo portável (sem widgets). Parser ChordPro, transpose.
//
// Espelhado em arion-web/src/chordEngine.ts: mudança aqui vai lá também.
import 'dart:math';
import '../models/song.dart';

/// Metadados achados no texto colado (diretivas ChordPro, "Tom: G", "Capo 2").
class SongMeta {
  String? title, artist, key;
  int? capo;
}

class ChordEngine {
  static const sharp = ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B'];
  static const flat = ['C', 'Db', 'D', 'Eb', 'E', 'F', 'Gb', 'G', 'Ab', 'A', 'Bb', 'B'];
  // Tons escritos com bemol. Gb fica de fora de propósito: é o mesmo tom de
  // F#, e cifra de violão usa F# (transpor G -1 dava "Gb, B/Eb, Db/F").
  static const _flatKeys = {'F', 'Bb', 'Eb', 'Ab', 'Db', 'Dm', 'Gm', 'Cm', 'Fm', 'Bbm', 'Ebm'};
  // grafias raras que não estão nas duas escalas acima
  static const _enharm = {'Cb': 11, 'Fb': 4, 'E#': 5, 'B#': 0};

  static int _noteId(String n) {
    final i = sharp.indexOf(n);
    if (i >= 0) return i;
    final j = flat.indexOf(n);
    return j >= 0 ? j : (_enharm[n] ?? -1);
  }

  static String transposeNote(String note, int steps, bool useFlat) {
    final i = _noteId(note);
    if (i < 0) return note;
    final j = ((i + steps) % 12 + 12) % 12;
    return (useFlat ? flat : sharp)[j];
  }

  // Raiz + qualidade + baixo opcional. O meio é preguiçoso e o baixo só conta
  // se for uma NOTA: "D7/9" é tensão (qualidade "7/9"), "D/F#" é baixo.
  static final _parts = RegExp(r'^([A-G][#b]?)(.*?)(?:/([A-G][#b]?))?$');

  static String transposeChord(String sym, int steps, bool useFlat) {
    if (!_isChord(sym)) return sym; // anotação: (2x), |, N.C. ...
    final m = _parts.firstMatch(sym);
    if (m == null) return sym;
    final root = transposeNote(m.group(1)!, steps, useFlat);
    final qual = m.group(2) ?? '';
    final bass = m.group(3) != null ? '/${transposeNote(m.group(3)!, steps, useFlat)}' : '';
    return '$root$qual$bass';
  }

  // ---- tokens ----

  // aceita sufixos em qualquer ordem: G7M, D9, D4, G7+, B7(4/9), A/C#, Cmaj7,
  // D7/9 (tensão com barra), Bø, Cº...
  static final _chordTok = RegExp(
      r'^[A-G][#b]?(?:maj|min|m|M|dim|aug|sus|add|º|°|ø|[0-9]+|[+\-]|[#b][0-9]+'
      r'|\([^)]*\)|/[A-G][#b]?|/[#b+\-]?[0-9]+[+\-#b]?)*$');

  // marcações que aparecem no meio das linhas de acorde e não podem
  // fazer a linha inteira virar letra: (2x), x2, bis, |, -, /, N.C., %
  static final _annotTok = RegExp(
      r'^(?:\(?\s*(?:\d+\s*[xX]|[xX]\s*\d+|bis|Bis|BIS)\s*\)?'
      r'|\|+:?|:?\|+|[-–—]+|/+|\.{2,}|%|N\.?C\.?)$');

  static bool _isChord(String t) => t.isNotEmpty && _chordTok.hasMatch(t);
  static bool _isAnnot(String t) => t.isNotEmpty && _annotTok.hasMatch(t);

  /// Acorde de verdade (não anotação) — usado p/ achar o tom.
  static bool isChordSymbol(String t) => _isChord(t);

  // remove parêntese DESBALANCEADO: "(D9"->"D9", "D4)"->"D4"; mantém "B7(4/9)", "A7(13)".
  static String _fixParens(String t) {
    if (t.startsWith('(') && !t.contains(')')) t = t.substring(1);
    if (t.endsWith(')') && !t.substring(0, t.length - 1).contains('(')) {
      t = t.substring(0, t.length - 1);
    }
    return t;
  }

  static final _ws = RegExp(r'\S+');

  /// Grafia do acorde como o resto do app espera: "am7" -> "Am7",
  /// "F♯m" -> "F#m", "CMaj7" -> "Cmaj7", "CΔ" -> "C7M". O que não é acorde
  /// volta como veio.
  static String arrumarAcorde(String t) {
    final limpo = t.trim();
    var r = limpo
        .replaceAll('♯', '#')
        .replaceAll('♭', 'b')
        .replaceAll(RegExp('Maj|MAJ'), 'maj')
        .replaceAll(RegExp('[Δ△]7?'), '7M');
    if (_isChord(r)) return r;
    r = r
        .replaceFirstMapped(RegExp(r'^[a-g]'), (m) => m[0]!.toUpperCase())
        .replaceFirstMapped(RegExp(r'/[a-g](?=[#b]?$)'), (m) => m[0]!.toUpperCase());
    return _isChord(r) ? r : limpo;
  }

  /// Acordes e marcações da linha, com a coluna de cada um; null se a linha
  /// é letra. Primeiro a leitura exata; se um item não encaixa, a tolerante.
  static List<Chord>? _lerAcordes(String line) {
    final out = <Chord>[];
    var temAcorde = false;
    for (final m in _ws.allMatches(line)) {
      final t = m.group(0)!;
      if (_isAnnot(t)) {
        out.add(Chord(t, m.start));
        continue;
      }
      final c = _fixParens(t);
      if (!_isChord(c)) return _lerTolerante(line);
      out.add(Chord(c, m.start));
      temAcorde = true;
    }
    return temAcorde ? out : null;
  }

  // "2 vezes", "(2 vezes)", "( 2x )" -> uma marcação só: 2x, (2x)
  static final _vezes = RegExp(
      r'(^|[\s|])((?:\(\s*)?)(\d+)\s*(?:vezes|vez|x)(?![A-Za-zÀ-ÿ0-9])((?:\s*\))?)',
      caseSensitive: false);
  static final _entreSeparadores = RegExp(r'[^\-–—|>→,;:]+');
  // acordes que também são palavra ("E a", "Em"): sozinhos não provam nada
  static const _podeSerPalavra = {'A', 'E', 'Em'};

  /// Leitura tolerante: vírgula, asterisco, "C-G-Am", "(G)", "2 vezes",
  /// minúsculo, ♯/♭. Só vale se TODO item da linha for acorde ou marcação e
  /// se houver um acorde que não possa ser palavra, p/ "E a" seguir letra.
  static List<Chord>? _lerTolerante(String line) {
    final out = <Chord>[];
    final resto = line.replaceAllMapped(_vezes, (m) {
      final marca = '${m[3]}x';
      out.add(Chord(m[2]!.isNotEmpty && m[4]!.isNotEmpty ? '($marca)' : marca,
          m.start + m[1]!.length));
      return m[1]! + ' ' * (m[0]!.length - m[1]!.length);
    });
    var acordes = 0;
    var certeza = false, minusculo = false, inequivoco = false;

    // false = não é acorde nem marcação
    bool item(String t, int pos) {
      if (_isAnnot(t)) {
        out.add(Chord(t, pos));
        return true;
      }
      final c = arrumarAcorde(t);
      if (!_isChord(c)) return false;
      out.add(Chord(c, pos));
      acordes++;
      if (!_podeSerPalavra.contains(c) && t != 'bb') certeza = true;
      if (t[0] != c[0]) minusculo = true;
      if (t.contains(RegExp(r'[0-9#♯/]'))) inequivoco = true;
      return true;
    }

    for (final m in _ws.allMatches(resto)) {
      var t = m.group(0)!;
      var pos = m.start;
      if (_isAnnot(t)) {
        item(t, pos);
        continue;
      }
      final ini = RegExp(r'^[,;:*]+').firstMatch(t)?.end ?? 0;
      t = t.substring(ini).replaceFirst(RegExp(r'[,;:.*…]+$'), '');
      pos += ini;
      if (RegExp(r'^\([^()]*\)$').hasMatch(t)) {
        t = t.substring(1, t.length - 1);
        pos++;
      } else {
        final semParen = _fixParens(t);
        if (t.startsWith('(') && !semParen.startsWith('(')) pos++;
        t = semParen;
      }
      if (t.isEmpty || item(t, pos)) continue;
      for (final p in _entreSeparadores.allMatches(t)) {
        if (!item(p.group(0)!, pos + p.start)) return null;
      }
    }
    if (!certeza || (minusculo && acordes < 2 && !inequivoco)) return null;
    return out..sort((a, b) => a.idx.compareTo(b.idx));
  }

  /// Linha só de acordes (e marcações), com pelo menos um acorde de verdade.
  static bool _isChordLine(String line) => _lerAcordes(line) != null;

  static SongLine _mergeChordLyric(String chordLine, String lyric) {
    final chords = _lerAcordes(chordLine) ?? <Chord>[];
    final maxCol = chords.fold<int>(0, (m, c) => max(m, c.idx));
    return SongLine(lyric.padRight(maxCol), chords);
  }

  // ---- colchetes inline ([G]letra) ----

  // "[Bis]", "[Fim]", "[Ad lib]" no meio da letra são texto, não acorde.
  // Só vira texto o que claramente é palavra; símbolo estranho continua
  // acorde p/ não perder cifra já salva com grafia fora do padrão.
  static final _palavra = RegExp(r'^[A-Za-zÀ-ÿ][a-zà-ÿ]{2,}$');
  static bool _bracketIsText(String c) {
    if (_isChord(arrumarAcorde(_fixParens(c)))) return false;
    // palavra ganha de anotação: "[Bis]" no meio da letra é texto, mas
    // "[(2x)]" e "[|]" (que o próprio editor gera) continuam marcação
    return c.trim().isEmpty || c.contains(RegExp(r'\s')) || _palavra.hasMatch(c);
  }

  static final _bracket = RegExp(r'\[([^\]]*)\]');

  static bool _hasInlineChord(String line) =>
      _bracket.allMatches(line).any((m) => !_bracketIsText(m.group(1)!));

  // "[C]Olá [G]mundo" -> SongLine(lyric:'Olá mundo', chords:[C@0, G@4])
  static SongLine parseLine(String raw) {
    final chords = <Chord>[];
    final buf = StringBuffer();
    var i = 0;
    while (i < raw.length) {
      if (raw[i] == '[') {
        final end = raw.indexOf(']', i);
        if (end > i) {
          final c = raw.substring(i + 1, end);
          if (!_bracketIsText(c)) {
            chords.add(Chord(arrumarAcorde(c), buf.length));
            i = end + 1;
            continue;
          }
        }
      }
      buf.write(raw[i]);
      i++;
    }
    return SongLine(buf.toString(), chords);
  }

  static String serializeLine(SongLine line) {
    final sorted = [...line.chords]..sort((a, b) => a.idx.compareTo(b.idx));
    final out = StringBuffer();
    var pos = 0;
    for (final c in sorted) {
      final at = c.idx.clamp(0, line.lyric.length);
      out.write(line.lyric.substring(pos, at));
      out.write('[${c.sym}]');
      pos = at;
    }
    out.write(line.lyric.substring(pos));
    return out.toString();
  }

  // Texto inteiro -> seções. Header de seção = linha começando com "#".
  static List<Section> parseSections(String text) {
    final sections = <Section>[];
    Section cur = Section('', []);
    var started = false;
    for (final raw in text.replaceAll('\r', '').split('\n')) {
      if (raw.startsWith('#')) {
        if (started) sections.add(cur);
        cur = Section(raw.substring(1).trim(), []);
        started = true;
      } else {
        cur.lines.add(parseLine(raw));
        started = true;
      }
    }
    sections.add(cur);
    return sections;
  }

  /// Tira as linhas em branco do FIM de cada seção (as de dentro ficam: são
  /// separação de grupo que o usuário pulou de propósito). Versões antigas do
  /// editor somavam uma linha em branco a cada troca texto<->visual.
  /// Devolve true se mudou algo.
  static bool trimSectionEnds(List<Section> sections) {
    var mudou = false;
    for (final s in sections) {
      while (s.lines.isNotEmpty &&
          s.lines.last.chords.isEmpty &&
          s.lines.last.lyric.trim().isEmpty) {
        s.lines.removeLast();
        mudou = true;
      }
    }
    return mudou;
  }

  /// Conserta linha de acordes que foi gravada como LETRA por versão antiga
  /// do parser (ex.: "D/F#   G7M" de antes de 7M ser reconhecido): ela fica
  /// preta e não transpõe. Junta com a letra de baixo, como o import faria.
  /// Mexe só nessas linhas; devolve quantas consertou.
  static int repairChordLines(List<Section> sections) {
    var n = 0;
    // "Em", "A", "E" sozinhos podem ser palavra: só conta com 2+ tokens ou
    // com cara inequívoca de acorde (número, baixo, sustenido/bemol)
    bool claramenteAcorde(String l) {
      final toks = _ws.allMatches(l).map((m) => m.group(0)!).toList();
      return toks.length >= 2 || toks.any((t) => t.contains(RegExp(r'[0-9/#b(]')));
    }

    // música inteira sem nenhum acorde, mas com linha que é claramente de
    // acorde: foi colada e o import falhou (ex.: invisível grudado em toda
    // linha). Importa de novo o texto todo: aí acorde sozinho ("D") e
    // "[Refrão]" também entram certo.
    final linhas = sections.expand((s) => s.lines).toList();
    final colagemFalhou = linhas.any((l) =>
        l.lyric.contains(_invisiveis) || RegExp(r'^\s*\[[^\]]+\]\s*$').hasMatch(l.lyric));
    if (colagemFalhou && linhas.every((l) => l.chords.isEmpty)) {
      bool deAcorde(SongLine l) {
        final t = l.lyric.replaceAll(_invisiveis, '');
        return t.trim().isNotEmpty && _isChordLine(t);
      }
      final temAcorde = linhas.any((l) =>
          deAcorde(l) && claramenteAcorde(l.lyric.replaceAll(_invisiveis, '')));
      if (temAcorde) {
        final texto = sections
            .map((s) => [
                  if (s.name.isNotEmpty) '[${s.name}]',
                  ...s.lines.map((l) => l.lyric),
                ].join('\n'))
            .join('\n\n');
        final novas = importText(texto);
        sections
          ..clear()
          ..addAll(novas);
        return linhas.where(deAcorde).length;
      }
    }

    for (final sec in sections) {
      // invisível colado do site (só em linha sem acorde: tirar caractere
      // mudaria a posição dos acordes)
      for (final l in sec.lines) {
        if (l.chords.isEmpty && l.lyric.contains(_invisiveis)) {
          l.lyric = l.lyric.replaceAll(_invisiveis, '');
          n++;
        }
      }
      final out = <SongLine>[];
      for (var i = 0; i < sec.lines.length; i++) {
        final l = sec.lines[i];
        if (l.chords.isEmpty &&
            l.lyric.trim().isNotEmpty &&
            _isChordLine(l.lyric) &&
            claramenteAcorde(l.lyric)) {
          final next = i + 1 < sec.lines.length ? sec.lines[i + 1] : null;
          final juntaCom = next != null &&
              next.chords.isEmpty &&
              next.lyric.trim().isNotEmpty &&
              !_isChordLine(next.lyric);
          out.add(_mergeChordLyric(l.lyric, juntaCom ? next.lyric : ''));
          if (juntaCom) i++;
          n++;
          continue;
        }
        out.add(l);
      }
      sec.lines
        ..clear()
        ..addAll(out);
    }
    return n;
  }

  static String serializeSections(List<Section> sections) {
    return sections.map((s) {
      final head = s.name.isNotEmpty ? '#${s.name}\n' : '';
      return head + s.lines.map(serializeLine).join('\n');
    }).join('\n\n');
  }

  /// Texto "acorde em cima da letra" (como nos sites de cifra), que o
  /// [importText] lê de volta. Bem mais fácil de ler que o [G] no meio da
  /// letra: é o do modo texto do editor, da comparação e do copiar.
  static String cifraEmCima(List<Section> sections) {
    final out = <String>[];
    for (final s in sections) {
      if (out.isNotEmpty) out.add('');
      if (s.name.isNotEmpty) out.add('#${s.name}');
      for (var k = 0; k < s.lines.length; k++) {
        final l = s.lines[k];
        final letra = l.lyric.trimRight();
        if (l.chords.isEmpty) {
          out.add(letra);
          continue;
        }
        final sorted = [...l.chords]..sort((a, b) => a.idx.compareTo(b.idx));
        var acordes = '';
        for (final c in sorted) {
          var col = c.idx < 0 ? 0 : c.idx;
          // acorde grudado no anterior: empurra (no texto, um espaço entre)
          if (acordes.isNotEmpty && col <= acordes.length) {
            col = acordes.length + 1;
          }
          acordes = acordes.padRight(col) + c.sym;
        }
        if (letra.trim().isNotEmpty) {
          out
            ..add(acordes)
            ..add(letra);
          continue;
        }
        // linha só de acordes seguida de letra sem acorde: no formato em
        // cima as duas se juntariam ao reimportar; vai como [G] [D]
        final prox = k + 1 < s.lines.length ? s.lines[k + 1] : null;
        final junta =
            prox != null &&
            prox.chords.isEmpty &&
            prox.lyric.trim().isNotEmpty;
        out.add(junta ? serializeLine(l).trimRight() : acordes);
      }
    }
    return out.join('\n');
  }

  // ---- limpeza do texto colado ----

  static final _inlineChord = RegExp(r'\[[A-G][#b]?[^\]]*\]');
  static final _sectionHead = RegExp(r'^\s*\[([^\]]+)\]\s*(.*)$');

  static final _htmlTag = RegExp(r'<[^>]*>');
  static final _tagResidue = RegExp(r'^[^<>]*>');
  static final _ccTrailing = RegExp('^\\s*["\']?>\\s*(\\S.*)\$');

  // TAB vira espaço até a próxima parada de 4 colunas — igual na linha de
  // acorde e na de letra, então o alinhamento entre as duas se mantém.
  static String _expandTabs(String s) {
    if (!s.contains('\t')) return s;
    final b = StringBuffer();
    for (final ch in s.split('')) {
      if (ch == '\t') {
        b.write(' ' * (4 - b.length % 4));
      } else {
        b.write(ch);
      }
    }
    return b.toString();
  }

  // Tags viram espaços p/ preservar a coluna do acorde; entidades decodificadas.
  static String _stripTags(String line) =>
      _expandTabs(line.replaceAllMapped(_htmlTag, (m) => ' ' * m.group(0)!.length)
          .replaceAll('&nbsp;', ' ')
          .replaceAll(' ', ' ') // espaço não separável de página web
          .replaceAll('&amp;', '&')
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>')
          .replaceAll('&quot;', '"')
          .replaceAll('&#39;', "'"));

  // Rede de segurança: sobrou fragmento de tag antes de um acorde -> vira espaço.
  static String _stripResidue(String line) {
    final m = _tagResidue.firstMatch(line);
    if (m == null) return line;
    final cand = ' ' * m.group(0)!.length + line.substring(m.end);
    return _isChordLine(cand) ? cand : line;
  }

  // ---- seções escritas em texto ----

  // "Refrão:", "REFRÃO", "1ª Parte", "Parte 2", "Primeira parte", "Intro: C G",
  // "Refrão (2x):", "Intro 2x: C G". Só vale com palavra-chave conhecida, p/ "E Jesus disse:"
  // continuar sendo letra.
  static final _textHead = RegExp(
      r'^\s*((?:(?:\d+\s*[ªºa°]?|primeira|segunda|terceira|quarta|quinta|sexta|'
      r's[ée]tima|[úu]ltima)\s+)?'
      r'(?:intro(?:du[çc][ãa]o)?|refr[ãa]o|pr[ée][-\s]?refr[ãa]o|coro|ponte|solo|'
      r'final|verso|estrofe|parte|interl[úu]dio|outro|chorus|verse|bridge|riff|'
      r'instrumental|(?:passagem|tag)(?=[^:]*:)|pré|pre)'
      r'(?:\s*\d+(?!\s*x))?(?:\s*\d+\s*x)?(?:\s*\([^)]*\))?)\s*:?(.*)$',
      caseSensitive: false);

  static final _headParen = RegExp(r'^\s*\(([^()]+)\)\s*:?\s*(\S.*)$');

  /// [nome, resto] se a linha é um cabeçalho de seção escrito por extenso.
  static List<String>? _textSection(String line) {
    // "(Intro) C G" = "Intro: C G"; "(Refrão)" sozinho é "repete o refrão"
    final par = _headParen.firstMatch(line);
    if (par != null) line = '${par[1]}: ${par[2]}';
    final m = _textHead.firstMatch(line);
    if (m == null) return null;
    // "Intro - C G": o traço é separador, não marcação
    final rest = m.group(2)!.replaceFirst(RegExp(r'^\s*[-–—]\s+(?=\S)'), '');
    // resto só pode ser vazio ou acordes ("Intro: C G Am"); se for letra,
    // é verso que começa com "Final", "Ponte"... e não cabeçalho
    if (rest.trim().isNotEmpty && !_isChordLine(rest)) return null;
    return [m.group(1)!.trim(), rest];
  }

  /// [nome, resto] p/ "[Refrão]" ou "[Intro] C G". Não vale quando o
  /// colchete é acorde/marcação: "[|] [C] [|] [G]" é linha ChordPro.
  static List<String>? _bracketSection(String line) {
    final m = _sectionHead.firstMatch(line);
    if (m == null) return null;
    final name = m.group(1)!.trim();
    final rest = m.group(2)!;
    if (_isChord(arrumarAcorde(_fixParens(name))) || _isAnnot(name) || _hasInlineChord(rest)) {
      return null;
    }
    return [name, rest];
  }

  static bool _isSectionLine(String l) =>
      l.startsWith('#') || _bracketSection(l) != null || _textSection(l) != null;

  // ---- metadados ----

  static final _directive = RegExp(r'^\s*\{\s*([A-Za-z_]+)\s*(?::\s*([^}]*))?\}\s*$');
  static final _tomLine = RegExp(r'^\s*tom\s*:\s*([A-G][#b]?m?)\b', caseSensitive: false);
  static final _capoLine =
      RegExp(r'^\s*capo(?:traste)?\b[^0-9\n]{0,20}(\d{1,2})', caseSensitive: false);

  /// Título/artista/tom/capo achados no texto (ChordPro ou "Tom: G").
  static SongMeta detectMeta(String text) {
    final meta = SongMeta();
    for (final raw in text.replaceAll('\r', '').split('\n')) {
      final d = _directive.firstMatch(raw);
      if (d != null) {
        final k = d.group(1)!.toLowerCase();
        final v = (d.group(2) ?? '').trim();
        if (v.isEmpty) continue;
        if (k == 'title' || k == 't') meta.title ??= v;
        if (k == 'subtitle' || k == 'st' || k == 'artist') meta.artist ??= v;
        if (k == 'key') meta.key ??= v;
        if (k == 'capo') meta.capo ??= int.tryParse(v);
        continue;
      }
      final t = _tomLine.firstMatch(raw);
      if (t != null) {
        meta.key ??= t.group(1);
        continue;
      }
      final c = _capoLine.firstMatch(raw);
      if (c != null) meta.capo ??= int.tryParse(c.group(1)!);
    }
    return meta;
  }

  /// Conserta o artefato de copiar/colar do Cifra Club: acorde que cairia
  /// depois do fim da letra vem em linha própria prefixada por `">`, seguido
  /// de uma repetição do trecho inteiro. Ex.:
  ///
  ///     C       G7    C
  ///     Estaremos aqui reunidos
  ///     ">C7
  ///     Estaremos aqui reunidos
  ///
  /// vira `C  G7  C  C7` sobre uma única letra.
  static List<String> _fixCifraClub(List<String> lines) {
    final out = <String>[];
    var i = 0;
    while (i < lines.length) {
      final m = _ccTrailing.firstMatch(lines[i]);
      final sym = m?.group(1)?.trimRight();
      if (sym == null || !_isChordLine(sym)) {
        out.add(lines[i++]);
        continue;
      }

      // letra dona do acorde: última linha de letra antes (pulando
      // linhas em branco e cabeçalhos de seção que também vêm duplicados)
      var j = out.length - 1;
      while (j >= 0 && (out[j].trim().isEmpty || _isSectionLine(out[j]))) {
        j--;
      }
      if (j < 0 || _isChordLine(out[j])) {
        out.add(lines[i++]);
        continue;
      }
      final lyric = out[j];
      final block = out.sublist(j + 1); // o que veio depois da letra

      // confere se logo abaixo vem a repetição: letra + mesmo bloco
      var k = i + 1;
      var dup = k < lines.length && lines[k] == lyric;
      if (dup) {
        k++;
        for (final b in block) {
          if (k >= lines.length || lines[k] != b) {
            dup = false;
            break;
          }
          k++;
        }
      }
      if (!dup) {
        out.add(lines[i++]);
        continue;
      }

      // anexa o acorde no fim da linha de acordes da letra
      final col = lyric.length + 1;
      if (j > 0 && _isChordLine(out[j - 1])) {
        out[j - 1] = out[j - 1].padRight(col) + sym;
      } else {
        out.insert(j, ''.padRight(col) + sym);
      }
      i = k; // descarta a duplicata
    }
    return out;
  }

  /// Caracteres invisíveis que vêm colados de sites (espaço de largura zero,
  /// BOM...): grudados no acorde, "​D" deixava de ser acorde.
  static final _invisiveis = RegExp('[​-‍⁠﻿]');

  static bool _isLyric(String? l) =>
      l != null &&
      l.trim().isNotEmpty &&
      !_isChordLine(l) &&
      !_isSectionLine(l) &&
      _directive.firstMatch(l) == null;

  /// Texto que veio com uma linha em branco entre o acorde e a letra (Word,
  /// WhatsApp...): sem tirar, o acorde ficava numa linha e a letra em outra.
  /// Só mexe se NENHUM acorde está colado na letra, p/ não juntar uma
  /// introdução com o primeiro verso.
  static List<String> _tirarEspacoDuplo(List<String> l) {
    bool vazia(int i) => l[i].trim().isEmpty;
    final vaos = <int>{};
    for (var i = 0; i + 1 < l.length; i++) {
      if (!_isChordLine(l[i])) continue;
      if (_isLyric(l[i + 1])) return l;
      if (i + 2 < l.length && vazia(i + 1) && _isLyric(l[i + 2])) vaos.add(i + 1);
    }
    if (vaos.isEmpty) return l;
    var tudoDuplo = true;
    for (var i = 0; i + 1 < l.length; i++) {
      if (!vazia(i) && !vazia(i + 1)) tudoDuplo = false;
    }
    if (!tudoDuplo && vaos.length < 2) return l;
    return [
      for (var i = 0; i < l.length; i++)
        // tudo duplo: cada vão perde uma linha em branco
        if (tudoDuplo ? !(vazia(i) && i > 0 && !vazia(i - 1)) : !vaos.contains(i)) l[i],
    ];
  }

  static List<Section> importText(String text) {
    final clean = text
        .replaceAll(_invisiveis, '')
        .replaceAll('\r', '')
        .split('\n')
        .map(_stripTags)
        .toList();
    final raw = _tirarEspacoDuplo(_fixCifraClub(clean).map(_stripResidue).toList());
    final sections = <Section>[];
    var cur = Section('', []);
    var started = false;
    // Linha em branco no fim da seção é só o separador: o serializador põe
    // uma entre seções, e sem tirar aqui cada ida e volta texto<->visual no
    // editor somava mais uma.
    void close() {
      while (cur.lines.isNotEmpty &&
          cur.lines.last.chords.isEmpty &&
          cur.lines.last.lyric.trim().isEmpty) {
        cur.lines.removeLast();
      }
      // seção sem nome e sem linha (sobra de metadado/linha em branco antes
      // do primeiro cabeçalho) não vira seção vazia
      if (cur.name.isNotEmpty || cur.lines.isNotEmpty) sections.add(cur);
    }

    void newSection(String name) {
      if (started) close();
      cur = Section(name, []);
      started = true;
    }

    for (var i = 0; i < raw.length; i++) {
      var line = raw[i];

      // diretivas ChordPro: {title}, {c: Refrão}, {soc} ... nunca viram letra
      final d = _directive.firstMatch(line);
      if (d != null) {
        final k = d.group(1)!.toLowerCase();
        final v = (d.group(2) ?? '').trim();
        if (const {'comment', 'c', 'ci', 'cb', 'comment_italic', 'comment_box', 'highlight'}
                .contains(k) &&
            v.isNotEmpty) {
          newSection(v);
        } else if (k == 'start_of_chorus' || k == 'soc') {
          newSection(v.isEmpty ? 'Refrão' : v);
        } else if (k == 'start_of_bridge' || k == 'sob') {
          newSection(v.isEmpty ? 'Ponte' : v);
        } else if (k == 'start_of_verse' || k == 'sov') {
          newSection(v);
        }
        continue;
      }

      // "Tom: G" e "Capotraste na 2ª casa" são metadado, não letra
      if (_tomLine.hasMatch(line) || _capoLine.hasMatch(line)) continue;

      if (line.startsWith('#')) {
        newSection(line.substring(1).trim());
        continue;
      }
      final bs = _bracketSection(line);
      if (bs != null) {
        newSection(bs[0]);
        if (bs[1].trim().isEmpty) continue;
        line = bs[1];
      } else {
        final ts = _textSection(line);
        if (ts != null) {
          newSection(ts[0]);
          if (ts[1].trim().isEmpty) continue;
          line = ts[1].trim(); // "Intro: C G" -> acordes a partir da coluna 0
        }
      }

      if (_inlineChord.hasMatch(line) && _hasInlineChord(line)) {
        cur.lines.add(parseLine(line));
        started = true;
        continue;
      }

      if (_isChordLine(line)) {
        final next = i + 1 < raw.length ? raw[i + 1] : null;
        if (_isLyric(next)) {
          cur.lines.add(_mergeChordLyric(line, next!));
          i++;
        } else {
          cur.lines.add(_mergeChordLyric(line, ''));
        }
        started = true;
        continue;
      }

      cur.lines.add(parseLine(line)); // texto puro (colchete que é texto fica)
      started = true;
    }
    if (started) close();
    return sections;
  }

  // primeiro acorde de verdade (p/ sugerir tom) — pula (2x), |, N.C.
  static String? firstChord(List<Section> sections) {
    for (final s in sections) {
      for (final l in s.lines) {
        final sorted = [...l.chords]..sort((a, b) => a.idx.compareTo(b.idx));
        for (final c in sorted) {
          if (_isChord(c.sym)) return c.sym;
        }
      }
    }
    return null;
  }

  /// Acordes do tom (campo harmônico) + os de passagem mais comuns, p/ a
  /// paleta do editor. Ex.: G -> G Am Bm C D Em F#° D7 ... ; Em -> Em F#° G Am Bm C D B7 ...
  static List<String> campoHarmonico(String key) {
    final m = _parts.firstMatch(key.trim());
    if (m == null || _noteId(m.group(1)!) < 0) return const [];
    final root = m.group(1)!;
    final qual = m.group(2) ?? '';
    final menor = qual.startsWith('m') && !qual.startsWith('maj');
    final bemol = _flatKeys.contains(menor ? '${root}m' : root);
    String n(int semitons) => transposeNote(root, semitons, bemol);
    final l = menor
        // i ii° III iv v VI VII + V7 (harmônica) e iv7/i7
        ? ['${n(0)}m', '${n(2)}°', n(3), '${n(5)}m', '${n(7)}m', n(8), n(10), '${n(7)}7', n(7), '${n(0)}m7', '${n(5)}m7']
        // I ii iii IV V vi vii° + V7, I7 (vai p/ IV), II7 (vai p/ V), I/3 e V/7
        : [n(0), '${n(2)}m', '${n(4)}m', n(5), n(7), '${n(9)}m', '${n(11)}°', '${n(7)}7', '${n(0)}7', '${n(2)}7',
           '${n(0)}/${n(4)}', '${n(7)}/${n(11)}', '${n(2)}m7', '${n(9)}m7', '${n(7)}sus4'];
    return l.toSet().toList();
  }

  /// Põe na linha [dst] os acordes da linha [src] (estrofes com a mesma
  /// melodia): mesma proporção na linha, encostando no começo da palavra.
  static List<Chord> copiarAcordes(SongLine src, SongLine dst) {
    final ls = src.lyric.length, ld = dst.lyric.length;
    final out = <Chord>[];
    for (final c in src.chords) {
      var i = ls == 0 || ld == 0 ? min(c.idx, ld) : (c.idx * ld / ls).round();
      i = _inicioDaPalavra(dst.lyric, i.clamp(0, ld));
      // dois acordes não ficam na mesma letra
      while (out.any((o) => o.idx == i) && i < ld) {
        i++;
      }
      out.add(Chord(c.sym, i));
    }
    return out;
  }

  // posição -> começo da palavra mais perto (ou a própria, se já for)
  static int _inicioDaPalavra(String s, int i) {
    if (i >= s.length || i == 0 || s[i - 1] == ' ') return i;
    var a = i, b = i;
    while (a > 0 && s[a - 1] != ' ') {
      a--;
    }
    while (b < s.length && s[b] != ' ') {
      b++;
    }
    if (b < s.length) b++; // começo da próxima palavra
    return (i - a) <= (b - i) || b >= s.length ? a : b;
  }

  static String rootOf(String chord) {
    final m = _parts.firstMatch(chord);
    return m != null ? m.group(1)! : chord;
  }

  // sugere tom pelo 1º acorde, mantendo "m" se for menor (ex.: Bm)
  static String? suggestKey(List<Section> sections) {
    final fc = firstChord(sections);
    if (fc == null) return null;
    final m = _parts.firstMatch(fc);
    if (m == null) return rootOf(fc);
    final root = m.group(1)!;
    final qual = m.group(2) ?? '';
    final minor = qual.startsWith('m') && !qual.startsWith('maj');
    return minor ? '${root}m' : root;
  }

  static bool _preferFlat(String key, int steps) {
    return _flatKeys.contains(transposeChord(key.isEmpty ? 'C' : key, steps, true));
  }

  static Song transposeSong(Song song, int steps) {
    final useFlat = _preferFlat(song.key, steps);
    final out = song.copy();
    out.key = transposeChord(song.key.isEmpty ? 'C' : song.key, steps, useFlat);
    for (final sec in out.sections) {
      for (final ln in sec.lines) {
        for (final c in ln.chords) {
          c.sym = transposeChord(c.sym, steps, useFlat);
        }
      }
    }
    return out;
  }

  // distância em semitons (-6..+5) de 'from' p/ 'to'
  static int stepsBetween(String from, String to) {
    final a = _noteId(from), b = _noteId(to);
    if (a < 0 || b < 0) return 0;
    var d = (b - a) % 12;
    if (d > 6) d -= 12;
    if (d < -6) d += 12;
    return d;
  }

  static final _rng = Random();
  static String uid() =>
      DateTime.now().millisecondsSinceEpoch.toRadixString(36) +
      _rng.nextInt(1 << 30).toRadixString(36);
}
