import 'package:arion/cloud/acervo.dart';
import 'package:arion/models/song.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('só publica sozinha a música minha que nunca foi publicada', () {
    Song s(String id, {String base = '', String dono = ''}) =>
        Song(id: id, title: 'A Paz', baseId: base)..dono = dono;
    final l = AcervoState.nuncaPublicadas([
      s('nova'),
      s('minha', dono: 'eu@x.com'),
      // publicada por outro aparelho; o acervo daqui ainda não recebeu
      s('publicada', base: 'chegando', dono: 'eu@x.com'),
      s('alheia', dono: 'z@x.com'),
    ], 'eu@x.com');
    expect(l.map((x) => x.id), ['nova', 'minha']);
  });
}
