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
}
