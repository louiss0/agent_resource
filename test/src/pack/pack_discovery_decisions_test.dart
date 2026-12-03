import 'package:agent_resource/src/pack/pack_discovery.dart';
import 'package:agent_resource/src/pack/pack_models.dart';
import 'package:agent_resource/src/pack/pack_requests.dart';
import 'package:test/test.dart';

void main() {
  PackDiscoveryCandidate candidate(
    String id,
    PackDiscoveryKind kind,
  ) => PackDiscoveryCandidate(
    id: id,
    path: '/source/$id',
    kind: kind,
    form: switch (kind) {
      PackDiscoveryKind.skill => PackDiscoveryForm.skill,
      PackDiscoveryKind.agent => PackDiscoveryForm.agentFile,
      PackDiscoveryKind.prompt => PackDiscoveryForm.template,
      PackDiscoveryKind.mcp => PackDiscoveryForm.mcpRegistration,
      PackDiscoveryKind.plugin => PackDiscoveryForm.portablePlugin,
    },
  );

  PackDiscoveryRequest request({List<PackResourceType> types = const []}) =>
      PackDiscoveryRequest(pack: 'owner/repo', types: types);

  group('comparePackDiscoveryCandidates', () {
    test('orders by kind first', () {
      final skill = candidate('zzz', PackDiscoveryKind.skill);
      final agent = candidate('aaa', PackDiscoveryKind.agent);
      expect(comparePackDiscoveryCandidates(skill, agent), lessThan(0));
      expect(comparePackDiscoveryCandidates(agent, skill), greaterThan(0));
    });

    test('orders by identifier within one kind', () {
      final first = candidate('alpha', PackDiscoveryKind.skill);
      final second = candidate('beta', PackDiscoveryKind.skill);
      expect(comparePackDiscoveryCandidates(first, second), lessThan(0));
      expect(comparePackDiscoveryCandidates(first, first), 0);
    });

    test('produces a deterministic sort', () {
      final candidates = [
        candidate('beta', PackDiscoveryKind.agent),
        candidate('alpha', PackDiscoveryKind.skill),
        candidate('alpha', PackDiscoveryKind.agent),
      ]..sort(comparePackDiscoveryCandidates);
      expect(
        candidates.map((candidate) => candidate.id).toList(),
        ['alpha', 'alpha', 'beta'],
      );
      expect(candidates.first.kind, PackDiscoveryKind.skill);
    });
  });

  group('packDiscoveryIncludes', () {
    test('includes everything without a type selection', () {
      expect(
        packDiscoveryIncludes(
          request(),
          candidate('a', PackDiscoveryKind.skill),
        ),
        isTrue,
      );
      expect(
        packDiscoveryIncludes(request(), candidate('b', PackDiscoveryKind.agent)),
        isTrue,
      );
    });

    test('matches kinds against the selection', () {
      expect(
        packDiscoveryIncludes(
          request(types: [PackResourceType.skill]),
          candidate('a', PackDiscoveryKind.skill),
        ),
        isTrue,
      );
      expect(
        packDiscoveryIncludes(
          request(types: [PackResourceType.skill]),
          candidate('a', PackDiscoveryKind.agent),
        ),
        isFalse,
      );
      expect(
        packDiscoveryIncludes(
          request(types: [PackResourceType.agent]),
          candidate('a', PackDiscoveryKind.agent),
        ),
        isTrue,
      );
    });
  });

  group('packDiscoveryTypeNames', () {
    test('defaults to every resource type', () {
      expect(packDiscoveryTypeNames(request()), ['skill', 'agent', 'prompt']);
    });

    test('names the explicit selection', () {
      expect(
        packDiscoveryTypeNames(request(types: [PackResourceType.plugin])),
        ['plugin'],
      );
    });
  });
}
