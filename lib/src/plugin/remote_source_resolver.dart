import 'dart:convert';

import 'package:logsmith/logsmith.dart';
import 'package:mamba/mamba.dart';

import '../diagnostics/app_diagnostics.dart';

import '../shared/bounded_json.dart';
import 'remote_contract.dart';
import 'remote_import_source.dart';
import 'remote_provider_http.dart';
import 'remote_provider_profile.dart';

String _sanitizeRemoteUrl(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null) return '[redacted]';
  return Uri(
    scheme: uri.scheme,
    host: uri.host.isEmpty ? null : uri.host,
    port: uri.hasPort ? uri.port : null,
    path: uri.path,
  ).toString();
}

/// The provider-resolved identity of one repository source.
///
/// [resolvedCommit] is always a full commit id: every selector — branch,
/// tag, commit or the default branch — resolves to one before acquisition,
/// and annotated tags are peeled.
final class ResolvedRemoteRepository {
  const ResolvedRemoteRepository({
    required this.repositoryId,
    required this.repositoryPath,
    required this.cloneUrl,
    required this.requestedRef,
    required this.resolvedCommit,
    required this.evidence,
  });

  /// The provider's own repository identifier (numeric id or slug pair).
  final String repositoryId;

  /// The canonical provider path of the repository.
  final String repositoryPath;

  /// The HTTPS Git smart-HTTP clone URL of the repository.
  final Uri cloneUrl;

  /// The exact refspec the acquisition fetches, e.g. `refs/heads/main` or a
  /// full commit id.
  final String requestedRef;

  /// The full commit id the selector resolved to.
  final String resolvedCommit;

  /// The provider evidence recorded in the snapshot source block.
  final Map<String, Object?> evidence;
}

/// The provider-resolved download coordinate of one artifact source.
///
/// [expectedSha256] is always populated: it comes from trusted operator
/// input, provider-documented digest evidence, or both — and conflicting
/// evidence is a refusal before any byte is downloaded.
final class ResolvedRemoteArtifact {
  const ResolvedRemoteArtifact({
    required this.downloadUrl,
    required this.expectedSha256,
    required this.evidence,
  });

  /// The provider download URL. Payload redirects are bounded separately by
  /// the acquisition service against the profile's delivery hosts.
  final Uri downloadUrl;

  /// The bare lowercase hex SHA-256 the payload must match.
  final String expectedSha256;

  /// The provider evidence recorded in the snapshot source block.
  final Map<String, Object?> evidence;
}

/// The parsed body and headers of one provider API exchange.
typedef _ApiResult = ({Object? json, Map<String, String> headers});

/// Resolves explicit remote sources against qualified provider profiles.
///
/// The resolver speaks only the documented API routes of the profile's
/// provider. It never discovers endpoints ambiently, never follows payload
/// redirects (metadata redirects are refused), and meters every response
/// body against the remote downloaded-bytes budget. Credentials come from
/// the explicitly named environment variable of the source and are sent
/// only to the profile's API origin.
final class RemoteSourceResolver {
  // ignore: prefer_initializing_formals
  RemoteSourceResolver({
    // ignore: prefer_initializing_formals
    required RemoteProviderHttpClient http,
    // ignore: prefer_initializing_formals
    required Map<String, String> environment,
    // ignore: prefer_initializing_formals
    Duration deadline = remoteReviewDeadline,
    Stopwatch? clock,
    // ignore: prefer_initializing_formals
    // ignore: prefer_initializing_formals
    AppDiagnostics? log,
    // ignore: prefer_initializing_formals
  }) : _http = http,
       // ignore: prefer_initializing_formals
       _environment = environment,
       // ignore: prefer_initializing_formals
       _deadline = deadline,
       _clock = clock ?? (Stopwatch()..start()),
       // ignore: prefer_initializing_formals
       _log = log;

  final RemoteProviderHttpClient _http;
  final Map<String, String> _environment;
  final Duration _deadline;
  final Stopwatch _clock;
  final AppDiagnostics? _log;

  var _downloadedBytes = 0;
  var _credentialChecked = false;

  /// The aggregate provider metadata bytes read by this resolver.
  int get downloadedBytes => _downloadedBytes;

  Duration get _remaining {
    final remaining = _deadline - _clock.elapsed;
    if (remaining <= Duration.zero) {
      throw MambaException('The remote review deadline elapsed.', exitCode: 3);
    }
    return remaining;
  }

  /// Resolves one repository source to a pinned commit.
  Future<ResolvedRemoteRepository> resolveRepository(
    RemoteProviderProfile profile,
    RemoteRepositorySource source,
  ) {
    _requireProfileMatch(profile, source);
    return switch (profile.provider) {
      RemoteProvider.github => _resolveGithubRepository(profile, source),
      RemoteProvider.gitlab => _resolveGitlabRepository(profile, source),
      RemoteProvider.bitbucket => _resolveBitbucketRepository(profile, source),
    };
  }

  /// Resolves one artifact source to a digest-bound download coordinate.
  Future<ResolvedRemoteArtifact> resolveArtifact(
    RemoteProviderProfile profile,
    RemoteArtifactSource source,
  ) async {
    _requireProfileMatch(profile, source);
    final candidate = switch (source.artifact) {
      RemoteGithubReleaseAssetSelector selector
          when profile.provider == RemoteProvider.github =>
        _githubReleaseAsset(profile, source, selector),
      RemoteGitlabPackageFileSelector selector
          when profile.provider == RemoteProvider.gitlab =>
        _gitlabPackageFile(profile, source, selector),
      RemoteGitlabReleaseLinkSelector selector
          when profile.provider == RemoteProvider.gitlab =>
        _gitlabReleaseLink(profile, source, selector),
      RemoteBitbucketDownloadSelector selector
          when profile.provider == RemoteProvider.bitbucket =>
        _bitbucketDownload(profile, source, selector),
      _ => throw MambaException(
        'The ${source.artifact.form} artifact form is not eligible for the '
        '${profile.provider.name} provider.',
        exitCode: 4,
      ),
    };
    final resolved = await candidate;
    return _finalizeArtifact(source, resolved);
  }

  void _requireProfileMatch(
    RemoteProviderProfile profile,
    RemoteImportSource source,
  ) {
    if (source.profile.id != profile.id) {
      throw MambaException(
        'The remote source profile does not match the qualified profile.',
        exitCode: 4,
      );
    }
  }

  // ---------------------------------------------------------------------
  // Provider plumbing
  // ---------------------------------------------------------------------

  /// The credential named by the source, or null when none is configured.
  /// A named-but-missing variable is a refusal: the operator asked for
  /// authenticated access and silently degrading would hide the failure.
  ///
  /// The acquisition layer needs the same credential for payload fetches,
  /// so the orchestrator resolves it through this method exactly once.
  String? credentialFor(RemoteImportSource source) {
    final name = source.credentialVariable;
    if (!_credentialChecked) {
      _credentialChecked = true;
      _log?.info(
        'remote credential availability checked',
        attrs: {
          'event': 'remote.credential.checked',
          'provider': source.profile.provider.name,
          'profile': source.profile.id,
          'requested': name != null,
          'present':
              name != null && (_environment[name]?.trim().isNotEmpty ?? false),
        },
      );
    }
    if (name == null) return null;
    if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name)) {
      throw MambaException(
        'The remote credential variable name is not a valid identifier.',
        exitCode: 4,
      );
    }
    final value = _environment[name];
    if (value == null || value.trim().isEmpty) {
      throw MambaException(
        'The remote credential variable $name is not set.',
        exitCode: 4,
      );
    }
    return value;
  }

  Map<String, String> _authHeaders(
    RemoteProvider provider,
    String? credential,
  ) {
    if (credential == null) return const <String, String>{};
    return switch (provider) {
      // GitLab personal access tokens authenticate through PRIVATE-TOKEN;
      // the other providers accept a Bearer token.
      RemoteProvider.gitlab => <String, String>{'private-token': credential},
      _ => <String, String>{'authorization': 'Bearer $credential'},
    };
  }

  Uri _apiUri(
    RemoteProviderProfile profile,
    List<String> segments, {
    Map<String, String>? query,
  }) {
    final base = profile.apiBase.path;
    final joined = segments.join('/');
    final path = base.isEmpty || base == '/' ? '/$joined' : '$base/$joined';
    return Uri(
      scheme: 'https',
      host: profile.apiBase.host,
      port: profile.apiBase.hasPort ? profile.apiBase.port : null,
      path: path,
      queryParameters: query,
    );
  }

  Future<_ApiResult> _apiGet(
    RemoteProviderProfile profile,
    List<String> segments, {
    Map<String, String>? query,
    required String? credential,
  }) async {
    final started = Stopwatch()..start();
    final uri = _apiUri(profile, segments, query: query);
    _log?.debug(
      'provider metadata request started',
      attrs: {
        'event': 'remote.provider.http_started',
        'provider': profile.provider.name,
        'profile': profile.id,
        'url': _sanitizeRemoteUrl(uri.toString()),
      },
    );
    final headers = <String, String>{
      'accept': 'application/json',
      ..._authHeaders(profile.provider, credential),
    };
    final RemoteProviderHttpResponse response;
    try {
      response = await _http.get(uri, headers: headers, timeout: _remaining);
    } on Exception {
      _log?.warning(
        'provider metadata request failed',
        attrs: {
          'event': 'remote.provider.http_failed',
          'provider': profile.provider.name,
          'profile': profile.id,
          'failure_category': 'transport',
          'duration_ms': started.elapsedMilliseconds,
        },
      );
      rethrow;
    }
    _downloadedBytes += response.body.length;
    _log?.debug(
      'provider metadata response received',
      attrs: {
        'event': 'remote.provider.http_completed',
        'provider': profile.provider.name,
        'profile': profile.id,
        'status': response.statusCode,
        'bytes': response.body.length,
        'duration_ms': started.elapsedMilliseconds,
      },
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      _log?.warning(
        'provider metadata response refused',
        attrs: {
          'event': 'remote.provider.http_refused',
          'provider': profile.provider.name,
          'profile': profile.id,
          'status': response.statusCode,
          'bytes': response.body.length,
          'failure_category': 'http_status',
          'duration_ms': started.elapsedMilliseconds,
        },
      );
      throw MambaException(
        'The ${profile.provider.name} API returned HTTP '
        '${response.statusCode} for ${uri.path}.',
        exitCode: 3,
      );
    }
    final String text;
    try {
      text = utf8.decode(response.body, allowMalformed: false);
    } on FormatException {
      throw MambaException(
        'The ${profile.provider.name} API returned invalid UTF-8.',
        exitCode: 3,
      );
    }
    final Object? json;
    try {
      json = BoundedJsonParser(text).parse();
    } on FormatException {
      throw MambaException(
        'The ${profile.provider.name} API returned invalid JSON.',
        exitCode: 3,
      );
    }
    return (json: json, headers: response.headers);
  }

  Map<String, Object?> _apiObject(_ApiResult result, String label) =>
      _object(result.json, label);

  // ---------------------------------------------------------------------
  // Shared validation and evidence helpers
  // ---------------------------------------------------------------------

  /// Splits a `owner/name` repository coordinate into exactly two safe
  /// segments.
  List<String> _splitRepository(String repository, String provider) {
    final parts = repository.split('/');
    if (parts.length != 2 ||
        parts.any(
          (part) =>
              part.isEmpty ||
              part.length > 100 ||
              !RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$').hasMatch(part),
        )) {
      throw MambaException(
        'The $provider repository must be an owner/name coordinate.',
        exitCode: 4,
      );
    }
    return parts;
  }

  /// Validates a GitLab repository path: one or more safe segments.
  String _requireGitlabPath(String repository) {
    final parts = repository.split('/');
    if (parts.isEmpty ||
        parts.length > 16 ||
        parts.any(
          (part) =>
              part.isEmpty ||
              part.length > 100 ||
              !RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$').hasMatch(part),
        )) {
      throw MambaException(
        'The GitLab repository must be a group/project path.',
        exitCode: 4,
      );
    }
    return repository;
  }

  /// Validates one operator-supplied selector text value.
  String _requireText(String value, String label) {
    if (value.trim().isEmpty ||
        value.length > 512 ||
        value.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
      throw MambaException(
        'The remote $label must be a nonblank bounded value.',
        exitCode: 4,
      );
    }
    return value;
  }

  /// Validates a branch or tag name against the Git ref safety rules the
  /// acquisition layer relies on.
  String _requireGitRef(String value, String label) {
    _requireText(value, label);
    if (value.startsWith('-') ||
        value.startsWith('/') ||
        value.endsWith('/') ||
        value.endsWith('.') ||
        value.endsWith('.lock') ||
        value.contains('..') ||
        value.contains('@{') ||
        value.contains('//') ||
        value.split('/').any((part) => part.startsWith('.'))) {
      throw MambaException(
        'The remote $label is not a usable Git ref name.',
        exitCode: 4,
      );
    }
    return value;
  }

  /// Validates a full hexadecimal commit id (SHA-1 or SHA-256 length).
  String _requireCommitId(String value) {
    final trimmed = value.trim().toLowerCase();
    if (!RegExp(r'^[0-9a-f]{40}(?:[0-9a-f]{24})?$').hasMatch(trimmed)) {
      throw MambaException(
        'The remote commit selector must be a full hexadecimal commit id.',
        exitCode: 4,
      );
    }
    return trimmed;
  }

  /// The fetch refspec for one resolved selector: an explicit commit id,
  /// a full branch or tag ref, or the resolved default branch.
  String _fetchRef(
    RemoteRepositorySelector selector,
    String resolvedCommit,
    String? resolvedBranch,
  ) => switch (selector) {
    RemoteCommitSelector() => resolvedCommit,
    RemoteBranchSelector(:final branch) => 'refs/heads/$branch',
    RemoteTagSelector(:final tag) => 'refs/tags/$tag',
    RemoteDefaultBranchSelector() => 'refs/heads/$resolvedBranch',
  };

  /// Merges the operator digest with provider evidence. Both present and
  /// different is a refusal; neither present is a refusal.
  ResolvedRemoteArtifact _finalizeArtifact(
    RemoteArtifactSource source,
    ({Uri downloadUrl, String? evidenceSha256, Map<String, Object?> evidence})
    candidate,
  ) {
    String? operatorDigest;
    if (source.expectedSha256 != null) {
      operatorDigest = normalizeRemoteSha256(source.expectedSha256!);
      if (operatorDigest == null) {
        throw MambaException(
          'The expected SHA-256 is not a valid digest.',
          exitCode: 4,
        );
      }
    }
    final evidenceDigest = candidate.evidenceSha256;
    if (operatorDigest != null &&
        evidenceDigest != null &&
        operatorDigest != evidenceDigest) {
      throw MambaException(
        'The operator digest conflicts with the provider digest evidence.',
        exitCode: 4,
      );
    }
    final expected = operatorDigest ?? evidenceDigest;
    if (expected == null) {
      throw MambaException(
        'The artifact has no expected SHA-256: supply one or select an '
        'artifact the provider documents a digest for.',
        exitCode: 4,
      );
    }
    return ResolvedRemoteArtifact(
      downloadUrl: candidate.downloadUrl,
      expectedSha256: expected,
      evidence: <String, Object?>{
        ...candidate.evidence,
        'expectedSha256': expected,
      },
    );
  }

  /// Validates a provider clone URL.
  ///
  /// A clone href may carry a username in its userinfo (Bitbucket embeds
  /// one); it is stripped because a credential never belongs in a stored
  /// remote URL — authentication flows through the named credential
  /// variable only.
  Uri _requireCloneUrl(RemoteProviderProfile profile, String raw) {
    final Uri parsed;
    try {
      parsed = Uri.parse(raw);
    } on FormatException {
      throw MambaException('The provider clone URL is not valid.', exitCode: 3);
    }
    return _requireDownloadUrl(
      profile,
      parsed.replace(userInfo: '').toString(),
      'clone URL',
    );
  }

  /// Validates a provider download URL: HTTPS on a host the profile
  /// qualifies (the API, repository or a documented delivery host).
  Uri _requireDownloadUrl(
    RemoteProviderProfile profile,
    String raw,
    String label,
  ) {
    final Uri uri;
    try {
      uri = Uri.parse(raw);
    } on FormatException {
      throw MambaException(
        'The provider $label is not a valid URL.',
        exitCode: 3,
      );
    }
    if (uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      throw MambaException(
        'The provider $label is not an eligible HTTPS download.',
        exitCode: 3,
      );
    }
    final host = uri.host.toLowerCase();
    final eligible =
        host == profile.apiBase.host.toLowerCase() ||
        host == profile.repositoryBase.host.toLowerCase() ||
        profile.allowsDeliveryHost(host);
    if (!eligible) {
      throw MambaException(
        'The provider $label leaves the qualified delivery hosts.',
        exitCode: 3,
      );
    }
    return uri;
  }

  // ---------------------------------------------------------------------
  // JSON field helpers — a malformed provider response fails closed.
  // ---------------------------------------------------------------------

  Map<String, Object?> _object(Object? value, String label) {
    if (value is! Map) {
      throw MambaException(
        'The provider $label response is not an object.',
        exitCode: 3,
      );
    }
    final result = <String, Object?>{};
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is! String) {
        throw MambaException(
          'The provider $label response has a non-text key.',
          exitCode: 3,
        );
      }
      result[key] = entry.value;
    }
    return result;
  }

  List<Object?> _list(Object? value, String label) {
    if (value is! List) {
      throw MambaException(
        'The provider $label response is not a list.',
        exitCode: 3,
      );
    }
    return value;
  }

  String _string(Map<String, Object?> map, String key, String label) {
    final value = map[key];
    if (value is! String || value.isEmpty) {
      throw MambaException('The provider $label is missing $key.', exitCode: 3);
    }
    return value;
  }

  String? _nullableString(Map<String, Object?> map, String key) {
    final value = map[key];
    if (value == null) return null;
    if (value is! String) {
      throw MambaException('The provider field $key is not text.', exitCode: 3);
    }
    return value;
  }

  int _integer(Map<String, Object?> map, String key, String label) {
    final value = map[key];
    if (value is! int) {
      throw MambaException(
        'The provider $label is missing integer $key.',
        exitCode: 3,
      );
    }
    return value;
  }

  /// Normalizes one provider digest field to bare lowercase hex, or null
  /// when the field is absent. A present-but-malformed digest is a refusal:
  /// corrupt evidence is not evidence.
  String? _digestField(Map<String, Object?> map, String key, String label) {
    final raw = map[key];
    if (raw == null) return null;
    if (raw is! String) {
      throw MambaException(
        'The provider $label digest $key is not text.',
        exitCode: 3,
      );
    }
    final normalized = normalizeRemoteSha256(raw);
    if (normalized == null) {
      throw MambaException(
        'The provider $label digest $key is not a SHA-256.',
        exitCode: 3,
      );
    }
    return normalized;
  }

  /// Percent-encodes one already-safe path segment.
  String _enc(String value) => Uri.encodeComponent(value);

  // ---------------------------------------------------------------------
  // GitHub
  // ---------------------------------------------------------------------

  Future<ResolvedRemoteRepository> _resolveGithubRepository(
    RemoteProviderProfile profile,
    RemoteRepositorySource source,
  ) async {
    final parts = _splitRepository(source.repository, 'GitHub');
    final owner = parts[0];
    final name = parts[1];
    final credential = credentialFor(source);
    final repoResult = await _apiGet(profile, [
      'repos',
      _enc(owner),
      _enc(name),
    ], credential: credential);
    final repo = _apiObject(repoResult, 'repository');
    final defaultBranch = _string(repo, 'default_branch', 'repository');
    final cloneUrl = _requireCloneUrl(
      profile,
      _string(repo, 'clone_url', 'repository'),
    );
    final repoEvidence = <String, Object?>{
      'id': _integer(repo, 'id', 'repository'),
      'fullName': _string(repo, 'full_name', 'repository'),
      'defaultBranch': defaultBranch,
    };
    final resolved = await _githubSelectorCommit(
      profile,
      owner,
      name,
      source.selector,
      defaultBranch,
      credential,
    );
    final requestedRef = _fetchRef(
      source.selector,
      resolved.commit,
      resolved.branchName,
    );
    return ResolvedRemoteRepository(
      repositoryId: '${repoEvidence['id']}',
      repositoryPath: '${repoEvidence['fullName']}',
      cloneUrl: cloneUrl,
      requestedRef: requestedRef,
      resolvedCommit: resolved.commit,
      evidence: <String, Object?>{
        'kind': 'repository',
        'provider': 'github',
        ...repoEvidence,
        'selector': source.selector.toEvidenceJson(),
        'requestedRef': requestedRef,
        'resolvedCommit': resolved.commit,
      },
    );
  }

  /// The commit a GitHub selector resolves to, plus the branch name a
  /// default-branch fetch needs.
  Future<({String commit, String? branchName})> _githubSelectorCommit(
    RemoteProviderProfile profile,
    String owner,
    String name,
    RemoteRepositorySelector selector,
    String defaultBranch,
    String? credential,
  ) async {
    switch (selector) {
      case RemoteCommitSelector(:final commit):
        final sha = _requireCommitId(commit);
        final result = await _apiGet(profile, [
          'repos',
          _enc(owner),
          _enc(name),
          'commits',
          sha,
        ], credential: credential);
        final body = _apiObject(result, 'commit');
        final resolved = _string(body, 'sha', 'commit').toLowerCase();
        if (resolved != sha) {
          throw MambaException(
            'The provider resolved a different commit than requested.',
            exitCode: 3,
          );
        }
        return (commit: resolved, branchName: null);
      case RemoteBranchSelector(:final branch):
        final ref = _requireGitRef(branch, 'branch');
        final result = await _apiGet(profile, [
          'repos',
          _enc(owner),
          _enc(name),
          'branches',
          _enc(ref),
        ], credential: credential);
        final body = _apiObject(result, 'branch');
        final commit = _object(body['commit'], 'branch commit');
        return (
          commit: _string(commit, 'sha', 'branch commit').toLowerCase(),
          branchName: ref,
        );
      case RemoteTagSelector(:final tag):
        final ref = _requireGitRef(tag, 'tag');
        final result = await _apiGet(profile, [
          'repos',
          _enc(owner),
          _enc(name),
          'git',
          'ref',
          'tags',
          _enc(ref),
        ], credential: credential);
        final body = _apiObject(result, 'tag ref');
        final object = _object(body['object'], 'tag ref object');
        final objectSha = _string(object, 'sha', 'tag ref object');
        final objectType = _string(object, 'type', 'tag ref object');
        if (objectType == 'commit') {
          return (commit: objectSha.toLowerCase(), branchName: ref);
        }
        if (objectType != 'tag') {
          throw MambaException(
            'The provider tag does not resolve to a commit or tag object.',
            exitCode: 3,
          );
        }
        final tagResult = await _apiGet(profile, [
          'repos',
          _enc(owner),
          _enc(name),
          'git',
          'tags',
          objectSha,
        ], credential: credential);
        final tagBody = _apiObject(tagResult, 'tag object');
        final target = _object(tagBody['object'], 'tag target');
        final targetType = _string(target, 'type', 'tag target');
        if (targetType != 'commit') {
          throw MambaException(
            'The provider tag does not peel to a commit.',
            exitCode: 3,
          );
        }
        return (
          commit: _string(target, 'sha', 'tag target').toLowerCase(),
          branchName: ref,
        );
      case RemoteDefaultBranchSelector():
        final ref = _requireGitRef(defaultBranch, 'default branch');
        final result = await _apiGet(profile, [
          'repos',
          _enc(owner),
          _enc(name),
          'branches',
          _enc(ref),
        ], credential: credential);
        final body = _apiObject(result, 'branch');
        final commit = _object(body['commit'], 'branch commit');
        return (
          commit: _string(commit, 'sha', 'branch commit').toLowerCase(),
          branchName: ref,
        );
    }
  }

  Future<
    ({Uri downloadUrl, String? evidenceSha256, Map<String, Object?> evidence})
  >
  _githubReleaseAsset(
    RemoteProviderProfile profile,
    RemoteArtifactSource source,
    RemoteGithubReleaseAssetSelector selector,
  ) async {
    final parts = _splitRepository(source.repository, 'GitHub');
    final releaseTag = _requireGitRef(selector.releaseTag, 'release tag');
    final assetName = _requireText(selector.assetName, 'asset name');
    final credential = credentialFor(source);
    final result = await _apiGet(profile, [
      'repos',
      _enc(parts[0]),
      _enc(parts[1]),
      'releases',
      'tags',
      _enc(releaseTag),
    ], credential: credential);
    final release = _apiObject(result, 'release');
    final assets = _list(release['assets'], 'release assets');
    Map<String, Object?>? asset;
    for (final entry in assets) {
      final candidate = _object(entry, 'release asset');
      if (_string(candidate, 'name', 'release asset') == assetName) {
        if (asset != null) {
          throw MambaException(
            'The release contains more than one asset with that name.',
            exitCode: 3,
          );
        }
        asset = candidate;
      }
    }
    if (asset == null) {
      throw MambaException(
        'The release does not contain the selected asset.',
        exitCode: 4,
      );
    }
    final downloadUrl = _requireDownloadUrl(
      profile,
      _string(asset, 'browser_download_url', 'release asset'),
      'asset download URL',
    );
    return (
      downloadUrl: downloadUrl,
      evidenceSha256: _digestField(asset, 'digest', 'release asset'),
      evidence: <String, Object?>{
        'kind': 'artifact',
        'form': selector.form,
        'releaseTag': releaseTag,
        'assetName': assetName,
        'assetId': _integer(asset, 'id', 'release asset'),
        'size': _integer(asset, 'size', 'release asset'),
        'providerDigest': _nullableString(asset, 'digest'),
      },
    );
  }

  // ---------------------------------------------------------------------
  // GitLab
  // ---------------------------------------------------------------------

  /// The numeric project id of one GitLab repository path.
  Future<int> _gitlabProjectId(
    RemoteProviderProfile profile,
    String repository,
    String? credential,
  ) async {
    final path = _requireGitlabPath(repository);
    final result = await _apiGet(profile, [
      'projects',
      _enc(path),
    ], credential: credential);
    final project = _apiObject(result, 'project');
    return _integer(project, 'id', 'project');
  }

  Future<ResolvedRemoteRepository> _resolveGitlabRepository(
    RemoteProviderProfile profile,
    RemoteRepositorySource source,
  ) async {
    final credential = credentialFor(source);
    final path = _requireGitlabPath(source.repository);
    final projectResult = await _apiGet(profile, [
      'projects',
      _enc(path),
    ], credential: credential);
    final project = _apiObject(projectResult, 'project');
    final projectId = _integer(project, 'id', 'project');
    final defaultBranch = _string(project, 'default_branch', 'project');
    final cloneUrl = _requireCloneUrl(
      profile,
      _string(project, 'http_url_to_repo', 'project'),
    );
    final resolved = await _gitlabSelectorCommit(
      profile,
      projectId,
      source.selector,
      defaultBranch,
      credential,
    );
    final requestedRef = _fetchRef(
      source.selector,
      resolved.commit,
      resolved.branchName,
    );
    return ResolvedRemoteRepository(
      repositoryId: '$projectId',
      repositoryPath: path,
      cloneUrl: cloneUrl,
      requestedRef: requestedRef,
      resolvedCommit: resolved.commit,
      evidence: <String, Object?>{
        'kind': 'repository',
        'provider': 'gitlab',
        'id': projectId,
        'path': path,
        'defaultBranch': defaultBranch,
        'selector': source.selector.toEvidenceJson(),
        'requestedRef': requestedRef,
        'resolvedCommit': resolved.commit,
      },
    );
  }

  Future<({String commit, String? branchName})> _gitlabSelectorCommit(
    RemoteProviderProfile profile,
    int projectId,
    RemoteRepositorySelector selector,
    String defaultBranch,
    String? credential,
  ) async {
    final base = ['projects', '$projectId'];
    switch (selector) {
      case RemoteCommitSelector(:final commit):
        final sha = _requireCommitId(commit);
        final result = await _apiGet(profile, [
          ...base,
          'repository',
          'commits',
          sha,
        ], credential: credential);
        final body = _apiObject(result, 'commit');
        final resolved = _string(body, 'id', 'commit').toLowerCase();
        if (resolved != sha) {
          throw MambaException(
            'The provider resolved a different commit than requested.',
            exitCode: 3,
          );
        }
        return (commit: resolved, branchName: null);
      case RemoteBranchSelector(:final branch):
        final ref = _requireGitRef(branch, 'branch');
        final result = await _apiGet(profile, [
          ...base,
          'repository',
          'branches',
          _enc(ref),
        ], credential: credential);
        final body = _apiObject(result, 'branch');
        final commit = _object(body['commit'], 'branch commit');
        return (
          commit: _string(commit, 'id', 'branch commit').toLowerCase(),
          branchName: ref,
        );
      case RemoteTagSelector(:final tag):
        final ref = _requireGitRef(tag, 'tag');
        final result = await _apiGet(profile, [
          ...base,
          'repository',
          'tags',
          _enc(ref),
        ], credential: credential);
        final body = _apiObject(result, 'tag');
        final commit = _object(body['commit'], 'tag commit');
        return (
          commit: _string(commit, 'id', 'tag commit').toLowerCase(),
          branchName: ref,
        );
      case RemoteDefaultBranchSelector():
        final ref = _requireGitRef(defaultBranch, 'default branch');
        final result = await _apiGet(profile, [
          ...base,
          'repository',
          'branches',
          _enc(ref),
        ], credential: credential);
        final body = _apiObject(result, 'branch');
        final commit = _object(body['commit'], 'branch commit');
        return (
          commit: _string(commit, 'id', 'branch commit').toLowerCase(),
          branchName: ref,
        );
    }
  }

  /// Follows GitLab list pagination, bounded at five pages.
  Future<List<Object?>> _gitlabList(
    RemoteProviderProfile profile,
    List<String> segments,
    Map<String, String> query,
    String? credential,
    String label,
  ) async {
    final items = <Object?>[];
    var page = 1;
    for (;;) {
      final result = await _apiGet(
        profile,
        segments,
        query: <String, String>{...query, 'per_page': '100', 'page': '$page'},
        credential: credential,
      );
      items.addAll(_list(result.json, label));
      final next = result.headers['x-next-page'];
      if (next == null || next.isEmpty) return items;
      page++;
      if (page > 5) {
        throw MambaException(
          'The provider $label pagination exceeded its bound.',
          exitCode: 3,
        );
      }
    }
  }

  /// The package-file SHA-256 evidence for one Generic Package coordinate,
  /// or null when the provider does not document one.
  Future<String?> _gitlabPackageDigest(
    RemoteProviderProfile profile,
    String projectRef,
    String packageName,
    String packageVersion,
    String fileName,
    String? credential,
  ) async {
    try {
      final packages = await _gitlabList(
        profile,
        ['projects', projectRef, 'packages'],
        <String, String>{
          'package_name': packageName,
          'package_type': 'generic',
          'package_version': packageVersion,
        },
        credential,
        'packages',
      );
      int? packageId;
      for (final entry in packages) {
        final package = _object(entry, 'package');
        if (_string(package, 'name', 'package') == packageName &&
            _string(package, 'version', 'package') == packageVersion &&
            _string(package, 'package_type', 'package') == 'generic') {
          if (packageId != null) {
            throw MambaException(
              'The provider reports more than one matching package.',
              exitCode: 3,
            );
          }
          packageId = _integer(package, 'id', 'package');
        }
      }
      if (packageId == null) return null;
      final files = await _gitlabList(
        profile,
        ['projects', projectRef, 'packages', '$packageId', 'package_files'],
        const <String, String>{},
        credential,
        'package files',
      );
      for (final entry in files) {
        final file = _object(entry, 'package file');
        if (_string(file, 'file_name', 'package file') == fileName) {
          return _digestField(file, 'file_sha256', 'package file');
        }
      }
      return null;
    } on MambaException {
      // An expired review budget is never degraded into "no evidence".
      if (_clock.elapsed >= _deadline) rethrow;
      // Digest evidence is optional: a provider lookup failure degrades to
      // "no evidence", which the artifact contract resolves through trusted
      // operator input — never through an unverified download.
      return null;
    }
  }

  /// The documented Generic Package download URL for one coordinate.
  Uri _gitlabPackageDownloadUrl(
    RemoteProviderProfile profile,
    String projectRef,
    String packageName,
    String packageVersion,
    String fileName,
  ) => _apiUri(profile, [
    'projects',
    projectRef,
    'packages',
    'generic',
    _enc(packageName),
    _enc(packageVersion),
    _enc(fileName),
  ]);

  Future<
    ({Uri downloadUrl, String? evidenceSha256, Map<String, Object?> evidence})
  >
  _gitlabPackageFile(
    RemoteProviderProfile profile,
    RemoteArtifactSource source,
    RemoteGitlabPackageFileSelector selector,
  ) async {
    final packageName = _requireText(selector.packageName, 'package name');
    final packageVersion = _requireText(
      selector.packageVersion,
      'package version',
    );
    final fileName = _requireText(selector.fileName, 'file name');
    if (fileName.contains('/')) {
      throw MambaException(
        'The remote file name must not contain a path separator.',
        exitCode: 4,
      );
    }
    final credential = credentialFor(source);
    final projectId = await _gitlabProjectId(
      profile,
      source.repository,
      credential,
    );
    final projectRef = '$projectId';
    final digest = await _gitlabPackageDigest(
      profile,
      projectRef,
      packageName,
      packageVersion,
      fileName,
      credential,
    );
    return (
      downloadUrl: _gitlabPackageDownloadUrl(
        profile,
        projectRef,
        packageName,
        packageVersion,
        fileName,
      ),
      evidenceSha256: digest,
      evidence: <String, Object?>{
        'kind': 'artifact',
        'form': selector.form,
        'projectId': projectId,
        'packageName': packageName,
        'packageVersion': packageVersion,
        'fileName': fileName,
      },
    );
  }

  /// Normalizes a release-link URL to an eligible Generic Package download
  /// coordinate on the same deployment, or null when the link does not name
  /// one.
  Uri? _gitlabLinkDownloadUrl(RemoteProviderProfile profile, String raw) {
    Uri uri;
    try {
      uri = raw.startsWith('/')
          ? Uri.parse('https://${profile.apiBase.authority}$raw')
          : Uri.parse(raw);
    } on FormatException {
      return null;
    }
    if (uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      return null;
    }
    final host = uri.host.toLowerCase();
    if (host != profile.apiBase.host.toLowerCase() &&
        host != profile.repositoryBase.host.toLowerCase()) {
      return null;
    }
    var path = uri.path;
    final basePath = profile.apiBase.path;
    if (basePath.isNotEmpty && basePath != '/') {
      if (path.startsWith('$basePath/')) {
        path = path.substring(basePath.length);
      } else if (path != basePath) {
        return null;
      }
    }
    const marker = '/packages/generic/';
    final index = path.indexOf(marker);
    if (index < 0) return null;
    final tail = path.substring(index + marker.length);
    final segments = tail.split('/');
    // package name, version, file name — each exactly one path segment.
    if (segments.length != 3 || segments.any((part) => part.isEmpty)) {
      return null;
    }
    final parts = path.substring(0, index).split('/');
    // The prefix must be /projects/{ref}, with the reference still in its
    // wire-encoded single-segment form.
    if (parts.length < 3 || parts[1] != 'projects' || parts[2].isEmpty) {
      return null;
    }
    final projectRef = parts[2];
    String decode(String part) {
      try {
        return Uri.decodeComponent(part);
      } on ArgumentError {
        return part;
      }
    }

    return _gitlabPackageDownloadUrl(
      profile,
      projectRef,
      decode(segments[0]),
      decode(segments[1]),
      decode(segments[2]),
    );
  }

  Future<
    ({Uri downloadUrl, String? evidenceSha256, Map<String, Object?> evidence})
  >
  _gitlabReleaseLink(
    RemoteProviderProfile profile,
    RemoteArtifactSource source,
    RemoteGitlabReleaseLinkSelector selector,
  ) async {
    final releaseTag = _requireGitRef(selector.releaseTag, 'release tag');
    final linkName = selector.linkName == null
        ? null
        : _requireText(selector.linkName!, 'link name');
    final credential = credentialFor(source);
    final projectId = await _gitlabProjectId(
      profile,
      source.repository,
      credential,
    );
    final result = await _apiGet(profile, [
      'projects',
      '$projectId',
      'releases',
      _enc(releaseTag),
    ], credential: credential);
    final release = _apiObject(result, 'release');
    final assets = _object(release['assets'], 'release assets');
    final links = _list(assets['links'], 'release asset links');
    final candidates = <Map<String, Object?>>[];
    for (final entry in links) {
      final link = _object(entry, 'release asset link');
      final name = _nullableString(link, 'name');
      if (linkName == null || name == linkName) {
        candidates.add(link);
      }
    }
    if (candidates.isEmpty) {
      throw MambaException(
        'The release does not contain the selected asset link.',
        exitCode: 4,
      );
    }
    if (candidates.length > 1) {
      throw MambaException(
        'The release link selection is ambiguous.',
        exitCode: 4,
      );
    }
    final link = candidates.single;
    final rawUrl = _string(link, 'url', 'release asset link');
    final downloadUrl = _gitlabLinkDownloadUrl(profile, rawUrl);
    if (downloadUrl == null) {
      throw MambaException(
        'The release link does not resolve to an eligible provider package '
        'download on this deployment.',
        exitCode: 4,
      );
    }
    // Recover the package coordinate from the normalized download path to
    // look up documented digest evidence.
    final coordinate = _packageCoordinate(profile, downloadUrl);
    String? digest;
    if (coordinate != null) {
      digest = await _gitlabPackageDigest(
        profile,
        coordinate.projectRef,
        coordinate.packageName,
        coordinate.packageVersion,
        coordinate.fileName,
        credential,
      );
    }
    return (
      downloadUrl: downloadUrl,
      evidenceSha256: digest,
      evidence: <String, Object?>{
        'kind': 'artifact',
        'form': selector.form,
        'releaseTag': releaseTag,
        'linkName': linkName,
        'projectId': projectId,
      },
    );
  }

  /// The Generic Package coordinate encoded in a package download URL.
  ({
    String projectRef,
    String packageName,
    String packageVersion,
    String fileName,
  })?
  _packageCoordinate(RemoteProviderProfile profile, Uri url) {
    var path = url.path;
    final basePath = profile.apiBase.path;
    if (basePath.isNotEmpty &&
        basePath != '/' &&
        path.startsWith('$basePath/')) {
      path = path.substring(basePath.length);
    }
    const projectsMarker = '/projects/';
    const marker = '/packages/generic/';
    final projectsIndex = path.indexOf(projectsMarker);
    final index = path.indexOf(marker);
    if (projectsIndex < 0 || index <= projectsIndex) return null;
    final projectRef = path.substring(
      projectsIndex + projectsMarker.length,
      index,
    );
    // The project reference must be exactly one path segment.
    if (projectRef.isEmpty || projectRef.contains('/')) return null;
    final tail = path.substring(index + marker.length).split('/');
    if (tail.length != 3 || tail.any((part) => part.isEmpty)) return null;
    String decode(String part) {
      try {
        return Uri.decodeComponent(part);
      } on ArgumentError {
        return part;
      }
    }

    return (
      // The project reference stays in its wire-encoded single-segment
      // form: it is only ever placed back into a URL path.
      projectRef: projectRef,
      packageName: decode(tail[0]),
      packageVersion: decode(tail[1]),
      fileName: decode(tail[2]),
    );
  }

  // ---------------------------------------------------------------------
  // Bitbucket
  // ---------------------------------------------------------------------

  /// The workspace/repository slug pair of one Bitbucket coordinate.
  List<String> _splitBitbucketRepository(String repository) =>
      _splitRepository(repository, 'Bitbucket');

  Future<ResolvedRemoteRepository> _resolveBitbucketRepository(
    RemoteProviderProfile profile,
    RemoteRepositorySource source,
  ) async {
    final parts = _splitBitbucketRepository(source.repository);
    final workspace = parts[0];
    final slug = parts[1];
    final credential = credentialFor(source);
    final repoResult = await _apiGet(profile, [
      'repositories',
      _enc(workspace),
      _enc(slug),
    ], credential: credential);
    final repo = _apiObject(repoResult, 'repository');
    final mainbranch = _object(repo['mainbranch'], 'repository mainbranch');
    final defaultBranch = _string(mainbranch, 'name', 'mainbranch');
    final cloneLinks = _list(
      repo['links'] is Map
          ? _object(repo['links'], 'repository links')['clone']
          : null,
      'clone links',
    );
    String? cloneUrl;
    for (final entry in cloneLinks) {
      final link = _object(entry, 'clone link');
      if (_string(link, 'name', 'clone link') == 'https') {
        cloneUrl = _string(link, 'href', 'clone link');
      }
    }
    if (cloneUrl == null) {
      throw MambaException(
        'The provider repository does not document an HTTPS clone URL.',
        exitCode: 3,
      );
    }
    final resolved = await _bitbucketSelectorCommit(
      profile,
      workspace,
      slug,
      source.selector,
      defaultBranch,
      credential,
    );
    final requestedRef = _fetchRef(
      source.selector,
      resolved.commit,
      resolved.branchName,
    );
    return ResolvedRemoteRepository(
      repositoryId: _string(repo, 'uuid', 'repository'),
      repositoryPath: _string(repo, 'full_name', 'repository'),
      cloneUrl: _requireCloneUrl(profile, cloneUrl),
      requestedRef: requestedRef,
      resolvedCommit: resolved.commit,
      evidence: <String, Object?>{
        'kind': 'repository',
        'provider': 'bitbucket',
        'uuid': _string(repo, 'uuid', 'repository'),
        'fullName': _string(repo, 'full_name', 'repository'),
        'defaultBranch': defaultBranch,
        'selector': source.selector.toEvidenceJson(),
        'requestedRef': requestedRef,
        'resolvedCommit': resolved.commit,
      },
    );
  }

  Future<({String commit, String? branchName})> _bitbucketSelectorCommit(
    RemoteProviderProfile profile,
    String workspace,
    String slug,
    RemoteRepositorySelector selector,
    String defaultBranch,
    String? credential,
  ) async {
    Future<String> commitFor(String revision, String label) async {
      final result = await _apiGet(profile, [
        'repositories',
        _enc(workspace),
        _enc(slug),
        'commits',
        _enc(revision),
      ], credential: credential);
      final body = _apiObject(result, label);
      return _string(body, 'hash', label).toLowerCase();
    }

    switch (selector) {
      case RemoteCommitSelector(:final commit):
        final sha = _requireCommitId(commit);
        final resolved = await commitFor(sha, 'commit');
        if (resolved != sha) {
          throw MambaException(
            'The provider resolved a different commit than requested.',
            exitCode: 3,
          );
        }
        return (commit: resolved, branchName: null);
      case RemoteBranchSelector(:final branch):
        final ref = _requireGitRef(branch, 'branch');
        return (commit: await commitFor(ref, 'branch'), branchName: ref);
      case RemoteTagSelector(:final tag):
        final ref = _requireGitRef(tag, 'tag');
        return (commit: await commitFor(ref, 'tag'), branchName: ref);
      case RemoteDefaultBranchSelector():
        final ref = _requireGitRef(defaultBranch, 'default branch');
        return (commit: await commitFor(ref, 'branch'), branchName: ref);
    }
  }

  Future<
    ({Uri downloadUrl, String? evidenceSha256, Map<String, Object?> evidence})
  >
  _bitbucketDownload(
    RemoteProviderProfile profile,
    RemoteArtifactSource source,
    RemoteBitbucketDownloadSelector selector,
  ) async {
    final parts = _splitBitbucketRepository(source.repository);
    final fileName = _requireText(selector.fileName, 'file name');
    if (fileName.contains('/')) {
      throw MambaException(
        'The remote file name must not contain a path separator.',
        exitCode: 4,
      );
    }
    // The Downloads endpoint answers with a redirect to the documented
    // signed delivery URL; the acquisition layer follows it inside the
    // profile's delivery hosts without forwarding credentials.
    final downloadUrl = _apiUri(profile, [
      'repositories',
      _enc(parts[0]),
      _enc(parts[1]),
      'downloads',
      _enc(fileName),
    ]);
    return (
      downloadUrl: downloadUrl,
      evidenceSha256: null,
      evidence: <String, Object?>{
        'kind': 'artifact',
        'form': selector.form,
        'workspace': parts[0],
        'repository': parts[1],
        'fileName': fileName,
      },
    );
  }
}
