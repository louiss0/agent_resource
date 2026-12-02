/// The scope a lifecycle operation or record applies to.
///
/// The enum lives in this tiny lower-level module so both the lifecycle
/// record model and the installation-route layer can depend on it without
/// closing an import cycle. `lifecycle_models.dart` re-exports it, so every
/// existing consumer import is unchanged.
enum LifecycleScope { project, user, all }
