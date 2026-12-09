import 'package:agent_resource/agent_resource.dart';
import 'package:mamba/executor.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  group('agent_resource', () {
    test(
      'wide root help renders the CRT banner, scanlines, and badges',
      () async {
        final result = await createExecutor(
          helpPresentation: HelpPresentation(color: false, width: 160),
        ).fake().execute(['--help']);

        expect(result, isA<MambaSuccessResult>());
        final output = (result as MambaSuccessResult).output!;

        // The figlet banner appears at the root scope.
        expect(output, contains('/\$\$\$\$\$\$\$'));
        // Scanline rules frame the header.
        expect(output, contains('═' * 40));
        // Tagline and version share one row inside the scanline frame.
        final taglineRow = output
            .split('\n')
            .firstWhere(
              (line) => line.contains(
                'MANAGE RESOURCES CONSUMED BY AI CODING HARNESSES.',
              ),
            );
        expect(taglineRow, contains('v0.1.0'));
        // Bracketed uppercase badges with padding introduce each section.
        for (final badge in ['[ USAGE ]', '[ COMMANDS ]', '[ HELP ]']) {
          expect(output, contains(badge), reason: badge);
        }
        // Every registered root command group is listed.
        for (final command in [
          'prompt',
          'authoring',
          'skill',
          'agent',
          'support',
          'pack',
          'config',
          'mcp',
          'context',
          'plugin',
        ]) {
          expect(
            output
                .split('\n')
                .any((line) => RegExp('^\\s*$command\\s').hasMatch(line)),
            isTrue,
            reason: command,
          );
        }
        // Intrinsic controls remain discoverable.
        for (final control in ['--help', '-h', '--version', '-v']) {
          expect(output, contains(control), reason: control);
        }
      },
    );

    test('narrow root help omits the banner but keeps the CRT frame', () async {
      final result = await createExecutor(
        helpPresentation: HelpPresentation(color: false, width: 80),
      ).fake().execute(['--help']);

      final output = (result as MambaSuccessResult).output!;

      expect(output, isNot(contains('/\$\$\$\$\$\$\$')));
      expect(output, contains('═' * 40));
      expect(output, contains('[ COMMANDS ]'));
    });

    group('skill', () {
      test(
        'group help uses the compact CRT header without the banner',
        () async {
          final result = await createExecutor(
            helpPresentation: HelpPresentation(color: false, width: 160),
          ).fake().execute(['skill', '--help']);

          final output = (result as MambaSuccessResult).output!;

          expect(output, isNot(contains('/\$\$\$\$\$\$')));
          expect(output, contains('═' * 40));
          expect(output, contains('AGENT_RESOURCE :: SKILL'));
          expect(output, contains('Manage skills.'));
          // Child commands remain discoverable at the group scope.
          expect(output, contains('[ COMMANDS ]'));
        },
      );
    });

    group('skill create', () {
      test('leaf help renders usage, inputs, and control flags', () async {
        final result = await createExecutor(
          helpPresentation: HelpPresentation(color: false, width: 160),
        ).fake().execute(['skill', 'create', '--help']);

        final output = (result as MambaSuccessResult).output!;

        expect(output, contains('AGENT_RESOURCE :: SKILL :: CREATE'));
        expect(output, contains('[ USAGE ]'));
        expect(output, contains('[ FLAGS ]'));
        for (final control in ['--help', '-h', '--version', '-v']) {
          expect(output, contains(control), reason: control);
        }
        // The banner belongs to the root scope alone.
        expect(output, isNot(contains('/\$\$\$\$\$\$')));
      });
    });

    test('long description renders as a badged ABOUT section', () async {
      final result = await createExecutor(
        helpPresentation: HelpPresentation(color: false, width: 160),
      ).fake().execute(['--help']);

      final output = (result as MambaSuccessResult).output!;

      expect(output, contains('[ ABOUT ]'));
      expect(output, contains('Common first tasks:'));
    });

    test('plain output contains no ANSI escapes', () async {
      final result = await createExecutor(
        helpPresentation: HelpPresentation(color: false, width: 160),
      ).fake().execute(['--help']);

      expect((result as MambaSuccessResult).output, isNot(contains('')));
    });

    test('colored output styles scanlines and badges in neon blue', () async {
      final result = await createExecutor(
        helpPresentation: HelpPresentation(color: true, width: 160),
      ).fake().execute(['--help']);

      final output = (result as MambaSuccessResult).output!;

      expect(output, contains('['));
      // The darker neon blue of the badges must appear.
      expect(output, contains('31;111;235'));
    });
  });
}
