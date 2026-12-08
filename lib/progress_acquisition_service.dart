import 'components/acquisition_progress.dart';
import 'src/services/acquisition_service.dart';

/// Composition-layer acquisition decorator that presents progress without
/// coupling acquisition or domain services to terminal UI.
final class ProgressAcquisitionService implements AcquisitionService {
  const ProgressAcquisitionService({
    required this.delegate,
    required this.progress,
  });

  final AcquisitionService delegate;
  final AcquisitionProgress progress;

  @override
  Future<AcquisitionWorkspace> acquire(AcquisitionRequest request) =>
      progress('Acquiring source', () => delegate.acquire(request));
}
