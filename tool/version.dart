// Numéro de version de b012_data : le fichier `version` à la racine en est la
// seule source ; ce script le recopie dans pubspec.yaml et vérifie que tout
// concorde (dont l'entrée du haut de CHANGELOG.md, que lui seul ne réécrit pas).
//
//   dart run tool/version.dart                recopie `version` dans pubspec.yaml
//   dart run tool/version.dart --verifier     ne modifie rien, échoue au moindre écart
//   ... --racine <dossier>                    autre racine de projet (essais)
//
// Seul `dart:io` est utilisé. Code de sortie : 0 tout concorde ; 1 écart,
// cible introuvable ou fichier `version` invalide ; 2 usage.
import 'dart:io';

/// Forme acceptée : X.Y.Z avec un numéro de build facultatif (+N).
final RegExp formeVersion = RegExp(r'^[0-9]+\.[0-9]+\.[0-9]+(\+[0-9]+)?$');

/// La ligne `version:` de pubspec.yaml : seul le numéro est capturé (groupe 2),
/// le reste de la ligne (commentaire éventuel) est conservé.
final RegExp ligneVersionPubspec = RegExp(
  r'^(version:[ \t]*)(\S+)(.*)$',
  multiLine: true,
);

/// Lit `version` : une seule ligne, sans espace autour, fin de ligne (LF ou
/// CRLF) facultative. Lève un [FormatException] sinon.
String lireVersion(String racine) {
  final File fichier = File('$racine/version');
  if (!fichier.existsSync()) {
    throw const FormatException('fichier `version` introuvable à la racine');
  }
  final String brut = fichier.readAsStringSync();
  final String texte = brut.endsWith('\r\n')
      ? brut.substring(0, brut.length - 2)
      : brut.endsWith('\n')
      ? brut.substring(0, brut.length - 1)
      : brut;
  if (!formeVersion.hasMatch(texte)) {
    throw FormatException(
      '`version` doit contenir une seule ligne X.Y.Z ou X.Y.Z+N, '
      'sans espace ni autre ligne (lu : ${brut.isEmpty ? 'vide' : brut.replaceAll('\r', r'\r').replaceAll('\n', r'\n')})',
    );
  }
  return texte;
}

/// Le numéro écrit dans pubspec.yaml, ou null s'il n'y a pas de ligne unique.
String? versionPubspec(String racine) {
  final File fichier = File('$racine/pubspec.yaml');
  if (!fichier.existsSync()) return null;
  final List<RegExpMatch> trouvees = ligneVersionPubspec
      .allMatches(fichier.readAsStringSync())
      .toList();
  return trouvees.length == 1 ? trouvees.single.group(2) : null;
}

/// Le titre de l'entrée du haut de CHANGELOG.md (`## X.Y.Z`), ou null.
String? versionChangelog(String racine) {
  final File fichier = File('$racine/CHANGELOG.md');
  if (!fichier.existsSync()) return null;
  for (final String ligne in fichier.readAsLinesSync()) {
    final RegExpMatch? m = RegExp(r'^##[ \t]+(\S+)[ \t]*$').firstMatch(ligne);
    if (m != null) return m.group(1);
  }
  return null;
}

/// Écarts entre `version` et chaque cible ; liste vide quand tout concorde.
List<String> ecarts(String racine, String version) {
  final List<String> problemes = <String>[];
  final String? pubspec = versionPubspec(racine);
  if (pubspec == null) {
    problemes.add('pubspec.yaml : ligne `version:` introuvable (ou en double)');
  } else if (pubspec != version) {
    problemes.add('pubspec.yaml : $pubspec au lieu de $version');
  }
  final String? changelog = versionChangelog(racine);
  if (changelog == null) {
    problemes.add('CHANGELOG.md : aucune entrée `## X.Y.Z` trouvée');
  } else if (changelog != version) {
    problemes.add(
      'CHANGELOG.md : entrée du haut $changelog au lieu de $version',
    );
  }
  return problemes;
}

/// Recopie [version] dans pubspec.yaml sans toucher au reste du fichier.
/// Faux si la ligne `version:` n'est pas trouvée exactement une fois.
bool ecrirePubspec(String racine, String version) {
  final File fichier = File('$racine/pubspec.yaml');
  if (!fichier.existsSync()) return false;
  final String texte = fichier.readAsStringSync();
  if (ligneVersionPubspec.allMatches(texte).length != 1) return false;
  fichier.writeAsStringSync(
    texte.replaceFirstMapped(
      ligneVersionPubspec,
      (Match m) => '${m.group(1)}$version${m.group(3)}',
    ),
  );
  return true;
}

int executer(List<String> args) {
  bool verifier = false;
  String racine = '.';
  for (int i = 0; i < args.length; i++) {
    if (args[i] == '--verifier') {
      verifier = true;
    } else if (args[i] == '--racine' && i + 1 < args.length) {
      racine = args[++i];
    } else {
      stderr.writeln(
        'Usage : dart run tool/version.dart [--verifier] [--racine <dossier>]',
      );
      return 2;
    }
  }
  final String version;
  try {
    version = lireVersion(racine);
  } on FormatException catch (e) {
    stderr.writeln('version : ${e.message}');
    return 1;
  }
  if (!verifier && !ecrirePubspec(racine, version)) {
    stderr.writeln(
      'pubspec.yaml : ligne `version:` introuvable (ou en double)',
    );
    return 1;
  }
  final List<String> problemes = ecarts(racine, version);
  for (final String p in problemes) {
    stderr.writeln(p);
  }
  if (problemes.isEmpty) {
    stdout.writeln('Tout concorde avec version : $version');
  }
  return problemes.isEmpty ? 0 : 1;
}

void main(List<String> args) => exit(executer(args));
