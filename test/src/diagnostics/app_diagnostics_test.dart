import 'package:agent_resource/src/diagnostics/app_diagnostics.dart';
import 'package:logsmith/logsmith.dart';
import 'package:test/test.dart';

void main() {
  group('AppDiagnostics', () {
    test('is silent by default', () {
      final log = AppDiagnostics.silent();
      log.info('not delivered');
      log.debug('not delivered');
      log.trace('not delivered');
    });

    test('gates operational, debug, and trace records by verbosity', () {
      final records = <Record>[];
      final log = AppDiagnostics.capturing(records.add, verbosity: 3);
      log.trace('trace event', attrs: {'event': 'trace.event'});
      log.debug('debug event', attrs: {'event': 'debug.event'});
      log.info('info event', attrs: {'event': 'info.event'});
      log.success('success event', attrs: {'event': 'success.event'});
      log.warning('warning event', attrs: {'event': 'warning.event'});
      log.error('error event', attrs: {'event': 'error.event'});
      log.failure('failure event', attrs: {'event': 'failure.event'});

      expect(records.map((record) => record.level), [
        Level.trace,
        Level.debug,
        Level.info,
        Level.success,
        Level.warning,
        Level.error,
        Level.error,
      ]);
      expect(records.map((record) => record.attrs['event']), [
        'trace.event',
        'debug.event',
        'info.event',
        'success.event',
        'warning.event',
        'error.event',
        'failure.event',
      ]);
    });

    test('count zero discards every level', () {
      final records = <Record>[];
      final log = AppDiagnostics.capturing(records.add);
      log.trace('trace');
      log.debug('debug');
      log.info('info');
      log.success('success');
      log.warning('warning');
      log.error('error');
      log.failure('failure');
      expect(records, isEmpty);
    });

    test('count one admits operational records but not debug or trace', () {
      final records = <Record>[];
      final log = AppDiagnostics.capturing(records.add, verbosity: 1);
      log.trace('trace');
      log.debug('debug');
      log.info('info');
      expect(records.single.level, Level.info);
    });

    test('derived attributes do not mutate the base logger', () {
      final records = <Record>[];
      final log = AppDiagnostics.capturing(records.add, verbosity: 1);
      final operation = log.withAttrs({'operation': 'install'});
      operation.info('started', attrs: {'operation': 'update'});
      log.info('standalone');
      expect(records[0].attrs['operation'], 'update');
      expect(records[1].attrs.containsKey('operation'), isFalse);
    });
  });
}
