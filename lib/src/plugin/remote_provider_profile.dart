import 'package:mamba/mamba.dart';

/// The git hosting provider a remote import profile speaks for.
///
/// The provider determines the documented API routes and artifact forms; it
/// never implies that a custom host is qualified — qualification is carried
/// by [RemoteDeployment] and the explicitly declared origins of the profile.
enum RemoteProvider { github, gitlab, bitbucket }

/// The deployment a [RemoteProviderProfile] is qualified for.
///
/// SaaS deployments roll their own releases, so [version] is null for them.
/// Self-managed and enterprise deployments are qualified only for the
/// explicitly named [version]; the remote contract refuses unknown versions
/// rather than assuming SaaS parity.
final class const RemoteDeployment({
  required final String name,
  final String? version,
});

/// An explicitly qualified remote provider profile.
///
/// A profile is never inferred from a hostname or from a response that looks
/// compatible: the operator selects the profile, and the profile declares
/// the HTTPS API and repository origins plus the delivery host suffixes the
/// provider documents for payload redirects. Credentials are sent only to
/// these configured origins and never forwarded across origins.
final class RemoteProviderProfile {
  const RemoteProviderProfile._({
    required this.id,
    required this.provider,
    required this.deployment,
    required this.apiBase,
    required this.repositoryBase,
    required this.deliveryHostSuffixes,
  });

  /// Qualifies an explicitly configured deployment.
  ///
  /// [apiBase] and [repositoryBase] must be HTTPS origins without
  /// credentials, query or fragment. [deliveryHostSuffixes] names the host
  /// suffixes the provider documents for payload delivery redirects; it
  /// must be non-empty because an unbounded redirect surface is not a
  /// qualified deployment. A deployment that pins a release [version] must
  /// supply it; SaaS deployments leave it null.
  factory RemoteProviderProfile.qualified({
    required String id,
    required RemoteProvider provider,
    required RemoteDeployment deployment,
    required Uri apiBase,
    required Uri repositoryBase,
    required Set<String> deliveryHostSuffixes,
  }) {
    if (id.trim().isEmpty) {
      throw MambaException(
        'A remote provider profile requires a nonblank identifier.',
        exitCode: 4,
      );
    }
    _requireHttpsOrigin(apiBase, 'API');
    _requireHttpsOrigin(repositoryBase, 'repository');
    if (deliveryHostSuffixes.isEmpty) {
      throw MambaException(
        'A qualified remote provider profile must declare the delivery '
        'hosts its provider documents.',
        exitCode: 4,
      );
    }
    for (final suffix in deliveryHostSuffixes) {
      final host = suffix.trim().toLowerCase();
      if (host.isEmpty ||
          host.contains('/') ||
          host.contains(':') ||
          host.startsWith('.') ||
          host.endsWith('.')) {
        throw MambaException(
          'Invalid remote delivery host suffix: $suffix',
          exitCode: 4,
        );
      }
    }
    return RemoteProviderProfile._(
      id: id,
      provider: provider,
      deployment: deployment,
      apiBase: apiBase,
      repositoryBase: repositoryBase,
      deliveryHostSuffixes: Set<String>.unmodifiable(
        deliveryHostSuffixes.map((suffix) => suffix.trim().toLowerCase()),
      ),
    );
  }

  /// The stable selector identifier of the profile.
  final String id;

  /// The provider whose documented API routes the profile speaks.
  final RemoteProvider provider;

  /// The deployment the profile is qualified for.
  final RemoteDeployment deployment;

  /// The HTTPS base of the provider's versioned API, including any API path
  /// prefix such as `/api/v4` or `/api/v3`.
  final Uri apiBase;

  /// The HTTPS web origin that also serves Git smart-HTTP for the
  /// provider's repositories.
  final Uri repositoryBase;

  /// Lowercase host suffixes the provider documents for payload delivery
  /// redirects. A redirect host matches when it equals a suffix or is a
  /// subdomain of it.
  final Set<String> deliveryHostSuffixes;

  /// Whether [host] is a documented delivery target of this profile.
  bool allowsDeliveryHost(String host) {
    final normalized = host.toLowerCase();
    return deliveryHostSuffixes.any(
      (suffix) =>
          normalized == suffix || normalized.endsWith('.$suffix'),
    );
  }

  @override
  String toString() => 'RemoteProviderProfile($id)';
}

void _requireHttpsOrigin(Uri uri, String label) {
  if (uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    throw MambaException(
      'A remote provider $label origin must be a plain HTTPS origin.',
      exitCode: 4,
    );
  }
}

/// The qualified SaaS profiles of the remote contract.
///
/// Custom and self-managed hosts are refused unless explicitly qualified
/// through [RemoteProviderProfile.qualified]; these three profiles are the
/// only ambient-free defaults the contract ships.
final class const RemoteProviderProfiles._();

/// GitHub.com: REST API at `api.github.com`, Git and releases on
/// `github.com`, assets delivered through `githubusercontent.com`.
///
/// These are `final`, not `const`: `Uri` factory constructors are not
/// constant expressions.
final RemoteProviderProfile githubComProfile = RemoteProviderProfile._(
  id: 'github-com',
  provider: RemoteProvider.github,
  deployment: RemoteDeployment(name: 'GitHub.com'),
  apiBase: Uri.https('api.github.com'),
  repositoryBase: Uri.https('github.com'),
  deliveryHostSuffixes: {'github.com', 'githubusercontent.com'},
);

/// GitLab.com: REST API v4 at `gitlab.com/api/v4`; package payloads may
/// redirect to the documented Google Cloud Storage delivery.
final RemoteProviderProfile gitLabComProfile = RemoteProviderProfile._(
  id: 'gitlab-com',
  provider: RemoteProvider.gitlab,
  deployment: RemoteDeployment(name: 'GitLab.com'),
  apiBase: Uri.https('gitlab.com', '/api/v4'),
  repositoryBase: Uri.https('gitlab.com'),
  deliveryHostSuffixes: {'gitlab.com', 'googleapis.com'},
);

/// Bitbucket Cloud: REST API 2.0 at `api.bitbucket.org/2.0`; Downloads
/// payloads redirect to the documented `bbuseruploads` S3 delivery.
final RemoteProviderProfile bitbucketCloudProfile = RemoteProviderProfile._(
  id: 'bitbucket-cloud',
  provider: RemoteProvider.bitbucket,
  deployment: RemoteDeployment(name: 'Bitbucket Cloud'),
  apiBase: Uri.https('api.bitbucket.org', '/2.0'),
  repositoryBase: Uri.https('bitbucket.org'),
  deliveryHostSuffixes: {'bitbucket.org', 'amazonaws.com'},
);

/// The shipped SaaS profiles, in declaration order.
final List<RemoteProviderProfile> remoteSaasProfiles =
    List<RemoteProviderProfile>.unmodifiable([
      githubComProfile,
      gitLabComProfile,
      bitbucketCloudProfile,
    ]);

/// Resolves a profile identifier to a shipped SaaS profile.
///
/// Returns null for unknown identifiers: custom hosts are never resolved
/// ambiently, and qualified deployments are constructed explicitly by the
/// operator through [RemoteProviderProfile.qualified].
RemoteProviderProfile? remoteSaasProfileById(String id) {
  for (final profile in remoteSaasProfiles) {
    if (profile.id == id) return profile;
  }
  return null;
}
