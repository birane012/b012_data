// Le fichier `version` est la seule source du numéro de version : pubspec.yaml
// et l'entrée du haut de CHANGELOG.md doivent y concorder (voir
// tool/version.dart, qui recopie `version` dans pubspec.yaml).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/version.dart' as outil;

Directory faux(String version, String pubspec, String changelog) {
  final Directory d = Directory.systemTemp.createTempSync('b012_version_');
  File('${d.path}/version').writeAsStringSync(version);
  File('${d.path}/pubspec.yaml').writeAsStringSync(pubspec);
  File('${d.path}/CHANGELOG.md').writeAsStringSync(changelog);
  return d;
}

void main() {
  test('version, pubspec.yaml et CHANGELOG.md concordent', () {
    final String version = outil.lireVersion('.');
    expect(outil.ecarts('.', version), isEmpty);
    expect(outil.executer(<String>['--verifier']), 0);
  });

  test(
    'le fichier version suit la forme X.Y.Z[+N], une fin de ligne au plus',
    () {
      final String brut = File('version').readAsStringSync();
      expect(
        brut,
        matches(RegExp(r'^[0-9]+\.[0-9]+\.[0-9]+(\+[0-9]+)?(\r?\n)?$')),
      );
    },
  );

  group('outil', () {
    late Directory dossier;
    tearDown(() => dossier.deleteSync(recursive: true));

    test('un écart de pubspec ou de CHANGELOG fait échouer --verifier', () {
      dossier = faux('2.1.0+1\n', 'name: x\nversion: 2.1.0\n', '## 2.1.0+1\n');
      expect(
        outil.executer(<String>['--verifier', '--racine', dossier.path]),
        1,
      );
      File(
        '${dossier.path}/pubspec.yaml',
      ).writeAsStringSync('version: 2.1.0+1\n');
      File('${dossier.path}/CHANGELOG.md').writeAsStringSync('## 2.1.0\n');
      expect(
        outil.executer(<String>['--verifier', '--racine', dossier.path]),
        1,
      );
    });

    test(
      'la recopie garde le reste de la ligne et du fichier, CRLF accepté',
      () {
        dossier = faux(
          '3.0.0+2\r\n',
          'name: x\r\nversion: 2.1.0+1 # note\r\ndescription: d\r\n',
          '## 3.0.0+2\n',
        );
        expect(outil.executer(<String>['--racine', dossier.path]), 0);
        expect(
          File('${dossier.path}/pubspec.yaml').readAsStringSync(),
          'name: x\r\nversion: 3.0.0+2 # note\r\ndescription: d\r\n',
        );
      },
    );

    test('cible introuvable : échec dans les deux modes', () {
      dossier = faux('1.0.0\n', 'name: x\n', '## 1.0.0\n');
      expect(outil.executer(<String>['--racine', dossier.path]), 1);
      expect(
        outil.executer(<String>['--verifier', '--racine', dossier.path]),
        1,
      );
    });

    test('chaque forme acceptée de version est admise', () {
      for (final String bon in <String>[
        '1.0.0',
        '1.0.0\n',
        '1.0.0\r\n',
        '2.1.0+1\n',
      ]) {
        final String n = bon.trim();
        dossier = faux(bon, 'version: $n\n', '## $n\n');
        expect(
          outil.executer(<String>['--verifier', '--racine', dossier.path]),
          0,
          reason: bon,
        );
        dossier.deleteSync(recursive: true);
      }
      dossier = Directory.systemTemp.createTempSync('b012_version_');
    });

    test(
      'version sur plusieurs lignes, avec espaces ou suffixe étranger : refusée',
      () {
        for (final String mauvais in <String>[
          '1.0.0\n\n',
          '1.0.0\r',
          '1.0.0\r\n\r\n',
          '1.0.0\r\n\n',
          '\n1.0.0\n',
          '1.0.0\n2.0.0\n',
          ' 1.0.0\n',
          '1.0.0 \n',
          '1.0.0-beta\n',
          '1.0\n',
          '',
        ]) {
          dossier = faux(mauvais, 'version: 1.0.0\n', '## 1.0.0\n');
          expect(
            outil.executer(<String>['--verifier', '--racine', dossier.path]),
            1,
            reason: mauvais,
          );
          dossier.deleteSync(recursive: true);
        }
        dossier = Directory.systemTemp.createTempSync('b012_version_');
      },
    );
  });
}
