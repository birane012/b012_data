// Le fichier `version` est la seule source du numéro de version : pubspec.yaml
// et l'entrée du haut de CHANGELOG.md doivent y concorder (voir
// tool/version.dart, qui recopie `version` dans pubspec.yaml).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/version.dart' as outil;

const List<int> bom = <int>[0xEF, 0xBB, 0xBF];

/// Un projet factice, supprimé à la fin de l'essai.
Directory faux(String version, String pubspec, String changelog) {
  final Directory d = Directory.systemTemp.createTempSync('b012_version_');
  addTearDown(() {
    if (d.existsSync()) d.deleteSync(recursive: true);
  });
  File('${d.path}/version').writeAsStringSync(version);
  File('${d.path}/pubspec.yaml').writeAsStringSync(pubspec);
  File('${d.path}/CHANGELOG.md').writeAsStringSync(changelog);
  return d;
}

int verifier(Directory d) =>
    outil.executer(<String>['--verifier', '--racine', d.path]);

int ecrire(Directory d) => outil.executer(<String>['--racine', d.path]);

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
    test('un écart de pubspec ou de CHANGELOG fait échouer --verifier', () {
      final Directory d = faux(
        '2.1.0+1\n',
        'name: x\nversion: 2.1.0\n',
        '## 2.1.0+1\n',
      );
      expect(verifier(d), 1);
      File('${d.path}/pubspec.yaml').writeAsStringSync('version: 2.1.0+1\n');
      File('${d.path}/CHANGELOG.md').writeAsStringSync('## 2.1.0\n');
      expect(verifier(d), 1);
    });

    test(
      'la recopie garde le reste de la ligne et du fichier, CRLF accepté',
      () {
        final Directory d = faux(
          '3.0.0+2\r\n',
          'name: x\r\nversion: 2.1.0+1 # note\r\ndescription: d\r\n',
          '## 3.0.0+2\n',
        );
        expect(ecrire(d), 0);
        expect(
          File('${d.path}/pubspec.yaml').readAsStringSync(),
          'name: x\r\nversion: 3.0.0+2 # note\r\ndescription: d\r\n',
        );
      },
    );

    test('cible introuvable : échec dans les deux modes', () {
      final Directory d = faux('1.0.0\n', 'name: x\n', '## 1.0.0\n');
      expect(ecrire(d), 1);
      expect(verifier(d), 1);
    });

    test('CHANGELOG absent : pubspec inchangé, sortie 1', () {
      final Directory d = faux('3.0.0\n', 'version: 2.1.0\n', '');
      File('${d.path}/CHANGELOG.md').deleteSync();
      expect(ecrire(d), 1);
      expect(
        File('${d.path}/pubspec.yaml').readAsStringSync(),
        'version: 2.1.0\n',
      );
    });

    test('CHANGELOG sans entrée : pubspec inchangé, sortie 1', () {
      final Directory d = faux('3.0.0\n', 'version: 2.1.0\n', 'rien\n');
      expect(ecrire(d), 1);
      expect(
        File('${d.path}/pubspec.yaml').readAsStringSync(),
        'version: 2.1.0\n',
      );
    });

    test('un pubspec à BOM recopié garde son BOM', () {
      final Directory d = faux('3.0.0\n', '', '## 3.0.0\n');
      final File pubspec = File('${d.path}/pubspec.yaml');
      pubspec.writeAsBytesSync(<int>[
        ...bom,
        ...utf8.encode('name: é\r\nversion: 2.1.0 # n\r\n'),
      ]);
      expect(ecrire(d), 0);
      expect(pubspec.readAsBytesSync(), <int>[
        ...bom,
        ...utf8.encode('name: é\r\nversion: 3.0.0 # n\r\n'),
      ]);
    });

    test("un fichier déjà à jour n'est pas réécrit", () {
      final Directory d = faux('2.1.0\n', 'version: 2.1.0\n', '## 2.1.0\n');
      final File pubspec = File('${d.path}/pubspec.yaml');
      final DateTime ancien = DateTime(2000);
      pubspec.setLastModifiedSync(ancien);
      final List<int> avant = pubspec.readAsBytesSync();
      expect(ecrire(d), 0);
      expect(pubspec.readAsBytesSync(), avant);
      expect(pubspec.lastModifiedSync(), ancien);
    });

    test('un CHANGELOG à BOM est lu', () {
      final Directory d = faux('2.1.0\n', 'version: 2.1.0\n', '');
      File(
        '${d.path}/CHANGELOG.md',
      ).writeAsBytesSync(<int>[...bom, ...utf8.encode('## 2.1.0\n')]);
      expect(verifier(d), 0);
    });

    test('chaque forme acceptée de version est admise', () {
      for (final String bon in <String>[
        '1.0.0',
        '1.0.0\n',
        '1.0.0\r\n',
        '2.1.0+1\n',
      ]) {
        final String n = bon.trim();
        final Directory d = faux(bon, 'version: $n\n', '## $n\n');
        expect(verifier(d), 0, reason: bon);
      }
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
          // Un BOM (ou tout octet non ASCII) est refusé comme par la CI.
          '﻿1.0.0\n',
          '1.0.0é\n',
        ]) {
          final Directory d = faux(mauvais, 'version: 1.0.0\n', '## 1.0.0\n');
          expect(verifier(d), 1, reason: mauvais);
        }
      },
    );
  });
}
