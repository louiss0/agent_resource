import 'dart:convert';
import 'dart:io';

import 'package:agent_resource/src/visualize/byte_level_bpe.dart';
import 'package:agent_resource/src/visualize/cl100k_base_pack.dart';
import 'package:agent_resource/src/visualize/mistral_tekken_pack.dart';
import 'package:agent_resource/src/visualize/o200k_base_pack.dart';
import 'package:agent_resource/src/visualize/tokenizer.dart';
import 'package:test/test.dart';

void main() {
  group('cl100k_base pure-Dart engine', () {
    late TokenizerAdapter tokenizer;
    late List<Map<String, Object?>> goldenCases;

    setUpAll(() {
      tokenizer = ByteLevelBpeTokenizer(cl100kBasePack);
      final fixture =
          jsonDecode(
                File('test/fixtures/visualize/cl100k_base_golden.json')
                    .readAsStringSync(),
              )
              as Map<String, Object?>;
      goldenCases = (fixture['cases'] as List<Object?>)
          .cast<Map<String, Object?>>();
    });

    test('declares exact local profile and full capabilities', () {
      final profile = tokenizer.profile;
      expect(profile.id, 'openai:cl100k_base');
      expect(profile.basis, TokenizerBasis.exactLocal);
      expect(profile.capabilities.count, isTrue);
      expect(profile.capabilities.ids, isTrue);
      expect(profile.capabilities.boundaries, isTrue);
      expect(profile.capabilities.offsets, isTrue);
    });

    test('matches Python tiktoken on every adversarial golden case', () {
      expect(goldenCases, isNotEmpty);
      for (final golden in goldenCases) {
        final name = golden['name'] as String;
        final text = golden['text'] as String;
        final expectedIds = (golden['ids'] as List<Object?>).cast<int>();
        final expectedOffsets = (golden['offsets'] as List<Object?>)
            .map((e) => (e as List<Object?>).cast<int>())
            .toList(growable: false);

        final spans = tokenizer.encode(text);
        final actualIds = spans.map((s) => s.id).toList(growable: false);
        final actualOffsets = spans
            .map((s) => <int>[s.startByte, s.endByte])
            .toList(growable: false);

        expect(actualIds, expectedIds, reason: 'IDs mismatch for "$name"');
        expect(
          actualOffsets,
          expectedOffsets,
          reason: 'UTF-8 byte offsets mismatch for "$name"',
        );
      }
    });
  });

  group('o200k_base pure-Dart engine (#260)', () {
    late TokenizerAdapter tokenizer;
    late List<Map<String, Object?>> goldenCases;

    setUpAll(() {
      tokenizer = ByteLevelBpeTokenizer(o200kBasePack);
      final fixture =
          jsonDecode(
                File('test/fixtures/visualize/o200k_base_golden.json')
                    .readAsStringSync(),
              )
              as Map<String, Object?>;
      goldenCases = (fixture['cases'] as List<Object?>)
          .cast<Map<String, Object?>>();
    });

    test('declares exact local profile and full capabilities', () {
      final profile = tokenizer.profile;
      expect(profile.id, 'openai:o200k_base');
      expect(profile.basis, TokenizerBasis.exactLocal);
      expect(profile.capabilities.count, isTrue);
      expect(profile.capabilities.ids, isTrue);
      expect(profile.capabilities.boundaries, isTrue);
      expect(profile.capabilities.offsets, isTrue);
    });

    test('matches Python tiktoken on every adversarial golden case', () {
      expect(goldenCases, isNotEmpty);
      for (final golden in goldenCases) {
        final name = golden['name'] as String;
        final text = golden['text'] as String;
        final expectedIds = (golden['ids'] as List<Object?>).cast<int>();
        final expectedOffsets = (golden['offsets'] as List<Object?>)
            .map((e) => (e as List<Object?>).cast<int>())
            .toList(growable: false);

        final spans = tokenizer.encode(text);
        final actualIds = spans.map((s) => s.id).toList(growable: false);
        final actualOffsets = spans
            .map((s) => <int>[s.startByte, s.endByte])
            .toList(growable: false);

        expect(actualIds, expectedIds, reason: 'IDs mismatch for "$name"');
        expect(
          actualOffsets,
          expectedOffsets,
          reason: 'UTF-8 byte offsets mismatch for "$name"',
        );
      }
    });
  });

  group('mistral:tekken pure-Dart engine (#263)', () {
    late TokenizerAdapter tokenizer;
    late List<Map<String, Object?>> goldenCases;

    setUpAll(() {
      tokenizer = ByteLevelBpeTokenizer(mistralTekkenPack);
      final fixture =
          jsonDecode(
                File('test/fixtures/visualize/mistral_tekken_golden.json')
                    .readAsStringSync(),
              )
              as Map<String, Object?>;
      goldenCases = (fixture['cases'] as List<Object?>)
          .cast<Map<String, Object?>>();
    });

    test('declares exact local profile and full capabilities', () {
      final profile = tokenizer.profile;
      expect(profile.id, 'mistral:tekken');
      expect(profile.basis, TokenizerBasis.exactLocal);
      expect(profile.capabilities.count, isTrue);
      expect(profile.capabilities.ids, isTrue);
      expect(profile.capabilities.boundaries, isTrue);
      expect(profile.capabilities.offsets, isTrue);
    });

    test('matches mistral-common on every adversarial golden case', () {
      expect(goldenCases, isNotEmpty);
      for (final golden in goldenCases) {
        final name = golden['name'] as String;
        final text = golden['text'] as String;
        final expectedIds = (golden['ids'] as List<Object?>).cast<int>();
        final expectedOffsets = (golden['offsets'] as List<Object?>)
            .map((e) => (e as List<Object?>).cast<int>())
            .toList(growable: false);

        final spans = tokenizer.encode(text);
        final actualIds = spans.map((s) => s.id).toList(growable: false);
        final actualOffsets = spans
            .map((s) => <int>[s.startByte, s.endByte])
            .toList(growable: false);

        expect(actualIds, expectedIds, reason: 'IDs mismatch for "$name"');
        expect(
          actualOffsets,
          expectedOffsets,
          reason: 'UTF-8 byte offsets mismatch for "$name"',
        );
      }
    });
  });

  group('TokenizerRegistry exact-or-absent', () {
    test('resolves all registered exact local profiles by id', () {
      final registry = TokenizerRegistry.defaultRegistry();
      expect(registry.resolve('openai:cl100k_base').profile.id, 'openai:cl100k_base');
      expect(registry.resolve('openai:o200k_base').profile.id, 'openai:o200k_base');
      expect(registry.resolve('mistral:tekken').profile.id, 'mistral:tekken');
    });

    test('rejects Claude profile with unpublished-tokenizer explanation', () {
      final registry = TokenizerRegistry.defaultRegistry();
      expect(
        () => registry.resolve('anthropic:claude'),
        throwsA(
          isA<UnsupportedTokenizerException>().having(
            (e) => e.message.toLowerCase(),
            'message',
            allOf(contains('claude'), contains('unpublished')),
          ),
        ),
      );
    });

    test('rejects unshipped lab profiles (qwen/deepseek/glm/kimi) per exact-or-absent (#264)', () {
      final registry = TokenizerRegistry.defaultRegistry();
      for (final id in <String>['qwen:qwen2.5', 'deepseek:v3', 'glm:glm4', 'kimi:k2']) {
        expect(
          () => registry.resolve(id),
          throwsA(
            isA<UnsupportedTokenizerException>().having(
              (e) => e.message,
              'message',
              allOf(
                contains(id),
                contains('exact-or-absent'),
                contains('openai:cl100k_base'),
                contains('openai:o200k_base'),
                contains('mistral:tekken'),
              ),
            ),
          ),
        );
      }
    });

    test('rejects unknown profile listing supported exact profiles', () {
      final registry = TokenizerRegistry.defaultRegistry();
      expect(
        () => registry.resolve('nonexistent:model'),
        throwsA(
          isA<UnsupportedTokenizerException>().having(
            (e) => e.message,
            'message',
            allOf(contains('nonexistent:model'), contains('openai:cl100k_base')),
          ),
        ),
      );
    });
  });
}
