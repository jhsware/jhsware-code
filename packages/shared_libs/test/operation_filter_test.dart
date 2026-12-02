import 'package:mcp_dart/mcp_dart.dart';
import 'package:test/test.dart';
import 'package:jhsware_code_shared_libs/shared_libs.dart';

void main() {
  const all = ['a', 'b', 'c', 'get_output', 'list_sessions', 'cancel'];
  const session = ['get_output', 'list_sessions', 'cancel'];

  group('registeredOperations', () {
    test('without flags returns every operation', () {
      expect(registeredOperations(all: all), all);
    });

    test('readOnly returns the read-only subset in the order of all', () {
      final ops = registeredOperations(
        all: all,
        readOnlySubset: const ['c', 'a'],
        readOnly: true,
      );

      expect(ops, ['a', 'c']);
    });

    test('readOnly false ignores the read-only subset', () {
      final ops = registeredOperations(
        all: all,
        readOnlySubset: const ['a'],
      );

      expect(ops, all);
    });

    test('only returns the listed operations plus alwaysRegistered', () {
      final ops = registeredOperations(
        all: all,
        only: const ['c', 'a'],
        alwaysRegistered: session,
      );

      expect(ops, ['a', 'c', 'get_output', 'list_sessions', 'cancel']);
    });

    test('an empty only list leaves just alwaysRegistered', () {
      final ops = registeredOperations(
        all: all,
        only: const [],
        alwaysRegistered: session,
      );

      expect(ops, session);
    });

    test('only without alwaysRegistered is strict', () {
      final ops = registeredOperations(all: all, only: const ['b']);

      expect(ops, ['b']);
    });

    test('readOnly and only together must both pass', () {
      final ops = registeredOperations(
        all: all,
        readOnlySubset: const ['a', 'b'],
        readOnly: true,
        only: const ['b', 'c'],
      );

      expect(ops, ['b']);
    });

    test('an unknown name in only throws naming it and the valid names', () {
      expect(
        () => registeredOperations(all: all, only: const ['a', 'bogus']),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            allOf(contains('bogus'), contains('Valid operations: a, b, c')),
          ),
        ),
      );
    });

    test('several unknown names are all named', () {
      expect(
        () => registeredOperations(all: all, only: const ['x', 'y']),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('Unknown operations: x, y'),
          ),
        ),
      );
    });
  });

  group('runnerSessionOperations', () {
    test('are get_output, list_sessions and cancel', () {
      expect(runnerSessionOperations, ['get_output', 'list_sessions', 'cancel']);
    });
  });

  group('operationNotRegisteredError', () {
    String text(CallToolResult result) =>
        (result.content.first as TextContent).text;

    test('null for a registered operation or none', () {
      expect(
        operationNotRegisteredError('a', const ['a'], startedWith: '--x'),
        isNull,
      );
      expect(
        operationNotRegisteredError(null, const ['a'], startedWith: '--x'),
        isNull,
      );
    });

    test('names the operation, the flag and what is available', () {
      final error = operationNotRegisteredError(
        'commit',
        const ['status', 'log'],
        startedWith: '--read-only',
      );
      expect(error, isNotNull);
      expect(text(error!), startsWith('Error: '));
      expect(text(error), contains('"commit"'));
      expect(text(error), contains('--read-only'));
      expect(text(error), contains('Available: status, log'));
    });
  });
}
