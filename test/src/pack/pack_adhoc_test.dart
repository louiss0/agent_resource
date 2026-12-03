import 'package:agent_resource/src/pack/pack_adhoc.dart';
import 'package:agent_resource/src/pack/pack_configuration.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  late fslib.FileSystem fs;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
  });

  group('classifyAdHocSource', () {
    test('classifies an existing directory as a local source', () {
      fs.directory('/repo').createSync();
      final source = classifyAdHocSource(
        'repo',
        cwd: '/',
        fileSystem: fs,
      );
      expect(source, isA<LocalPackSource>());
      expect((source! as LocalPackSource).path, '/repo');
    });

    test('classifies owner/repository shorthand as a GitHub source', () {
      final source = classifyAdHocSource(
        'owner/repo',
        cwd: '/',
        fileSystem: fs,
      );
      expect(source, isA<GitHubPackSource>());
      final github = source! as GitHubPackSource;
      expect(github.host, 'github.com');
      expect(github.repository, 'owner/repo');
    });

    test('classifies a two-segment GitHub URL as a GitHub source', () {
      final source = classifyAdHocSource(
        'https://github.com/owner/repo',
        cwd: '/',
        fileSystem: fs,
      );
      expect(source, isA<GitHubPackSource>());
      expect((source! as GitHubPackSource).repository, 'owner/repo');
    });

    test('strips a .git suffix from GitHub URLs', () {
      final source = classifyAdHocSource(
        'https://github.com/owner/repo.git',
        cwd: '/',
        fileSystem: fs,
      );
      expect(source, isA<GitHubPackSource>());
      expect((source! as GitHubPackSource).repository, 'owner/repo');
    });

    test('classifies an scp-style locator as a Git source', () {
      final source = classifyAdHocSource(
        'git@github.com:owner/repo.git',
        cwd: '/',
        fileSystem: fs,
      );
      expect(source, isA<GitPackSource>());
    });

    test('normalizes a git+https URL to https', () {
      final source = classifyAdHocSource(
        'git+https://example.com/owner/repo.git',
        cwd: '/',
        fileSystem: fs,
      );
      expect(source, isA<GitPackSource>());
      expect(
        (source! as GitPackSource).url,
        'https://example.com/owner/repo.git',
      );
    });

    test('classifies other HTTPS locators as downloads', () {
      final source = classifyAdHocSource(
        'https://example.com/archive.tar.gz',
        cwd: '/',
        fileSystem: fs,
      );
      expect(source, isA<DownloadPackSource>());
    });

    test('returns null for unrecognized input', () {
      expect(
        classifyAdHocSource('???', cwd: '/', fileSystem: fs),
        isNull,
      );
    });
  });

  group('adHocPackKey', () {
    test('keeps the repository identity for github.com sources', () {
      expect(
        adHocPackKey(
          const GitHubPackSource(host: 'github.com', repository: 'Owner/Repo'),
        ),
        'owner/repo',
      );
    });

    test('includes the host for non-default GitHub hosts', () {
      expect(
        adHocPackKey(
          const GitHubPackSource(
            host: 'git.example.com',
            repository: 'owner/repo',
          ),
        ),
        'git.example.com/owner/repo',
      );
    });

    test('hashes non-GitHub identities deterministically', () {
      final first = adHocPackKey(const LocalPackSource(path: '/repo'));
      expect(first, startsWith('adhoc-'));
      expect(first, adHocPackKey(const LocalPackSource(path: '/repo')));
    });
  });

  group('adHocUpdateTrack', () {
    test('tracks HEAD for git sources', () {
      expect(
        adHocUpdateTrack(
          const GitHubPackSource(host: 'github.com', repository: 'o/r'),
        ).track,
        isA<BranchTrack>(),
      );
      expect(
        adHocUpdateTrack(const GitPackSource(url: 'u')).track,
        isA<BranchTrack>(),
      );
    });

    test('re-resolves download locators', () {
      expect(
        adHocUpdateTrack(const DownloadPackSource(url: 'u')).track,
        isA<DownloadTrack>(),
      );
    });

    test('follows local directories locally', () {
      expect(
        adHocUpdateTrack(const LocalPackSource(path: '/p')).track,
        isA<LocalTrack>(),
      );
    });
  });

  group('samePackSource', () {
    test('matches GitHub sources case-insensitively', () {
      expect(
        samePackSource(
          const GitHubPackSource(host: 'GitHub.com', repository: 'Owner/Repo'),
          const GitHubPackSource(host: 'github.com', repository: 'owner/repo'),
          fileSystem: fs,
        ),
        isTrue,
      );
    });

    test('distinguishes different source kinds', () {
      expect(
        samePackSource(
          const GitPackSource(url: 'https://example.com/r.git'),
          const DownloadPackSource(url: 'https://example.com/r.git'),
          fileSystem: fs,
        ),
        isFalse,
      );
    });
  });

  group('validAdHocRepository', () {
    test('accepts owner/repository shapes', () {
      expect(validAdHocRepository('owner/repo'), isTrue);
      expect(validAdHocRepository('ow-ner/re.po_2'), isTrue);
    });

    test('rejects malformed repositories', () {
      expect(validAdHocRepository('owner'), isFalse);
      expect(validAdHocRepository('owner/repo/extra'), isFalse);
      expect(validAdHocRepository('../repo'), isFalse);
      expect(validAdHocRepository('owner/'), isFalse);
    });
  });

  group('adHocPack', () {
    test('synthesizes the definition of a shorthand source', () {
      final pack = adHocPack('owner/repo', cwd: '/', fileSystem: fs);
      expect(pack, isNotNull);
      expect(pack!.key, 'owner/repo');
      expect(pack.source, isA<GitHubPackSource>());
      expect(pack.install.targets, isEmpty);
    });

    test('returns null for unclassifiable input', () {
      expect(adHocPack('???', cwd: '/', fileSystem: fs), isNull);
    });
  });

  group('adHocRegistrationContent', () {
    PackDefinition packFor(PackSource source) => adHocPackDefinition(source);

    test('adds the schema header to an empty configuration', () {
      final content = adHocRegistrationContent(
        packFor(const GitHubPackSource(host: 'github.com', repository: 'o/r')),
        existing: '',
        configDirectory: '/config',
        fileSystem: fs,
      );
      expect(content, startsWith('schema_version = 1\n'));
      expect(content, contains('[packs."o/r".source]'));
      expect(content, contains('kind = "github"'));
      // The composed content must remain a valid configuration.
      PackConfiguration.parse(content, configPath: '/config/config.toml');
    });

    test('separates the block from unterminated existing content', () {
      final content = adHocRegistrationContent(
        packFor(const GitHubPackSource(host: 'github.com', repository: 'o/r')),
        existing: 'schema_version = 1',
        configDirectory: '/config',
        fileSystem: fs,
      );
      expect(content, contains('schema_version = 1\n\n[packs.'));
      PackConfiguration.parse(content, configPath: '/config/config.toml');
    });

    test('stores local paths relative to the config directory', () {
      final content = adHocRegistrationContent(
        packFor(const LocalPackSource(path: '/config/nested/pack')),
        existing: '',
        configDirectory: '/config',
        fileSystem: fs,
      );
      expect(content, contains('path = "nested/pack"'));
      PackConfiguration.parse(content, configPath: '/config/config.toml');
    });

    test('keeps local paths outside the config directory absolute', () {
      final content = adHocRegistrationContent(
        packFor(const LocalPackSource(path: '/elsewhere/pack')),
        existing: '',
        configDirectory: '/config',
        fileSystem: fs,
      );
      expect(content, contains('path = "/elsewhere/pack"'));
    });

    test('records the branch track for git sources', () {
      final content = adHocRegistrationContent(
        packFor(const GitPackSource(url: 'https://example.com/r.git')),
        existing: '',
        configDirectory: '/config',
        fileSystem: fs,
      );
      expect(content, contains('track = { kind = "branch", name = "HEAD" }'));
      PackConfiguration.parse(content, configPath: '/config/config.toml');
    });

    test('omits the update table for download sources', () {
      final content = adHocRegistrationContent(
        packFor(const DownloadPackSource(url: 'https://example.com/a.tgz')),
        existing: '',
        configDirectory: '/config',
        fileSystem: fs,
      );
      expect(content, isNot(contains('.update]')));
      PackConfiguration.parse(content, configPath: '/config/config.toml');
    });
  });
}
