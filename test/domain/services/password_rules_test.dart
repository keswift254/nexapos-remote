import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/result.dart';
import 'package:nexapos_mobile/core/utils/clock.dart';
import 'package:nexapos_mobile/core/utils/id_generator.dart';
import 'package:nexapos_mobile/data/local/database.dart';
import 'package:nexapos_mobile/data/local/sync_metadata.dart';
import 'package:nexapos_mobile/data/repositories/user_repository_impl.dart';
import 'package:nexapos_mobile/domain/entities/user_role.dart';
import 'package:nexapos_mobile/domain/services/auth_service.dart';
import 'package:nexapos_mobile/domain/services/password_rules.dart';

import '../../support/fake_secure_storage.dart';

// Whoever sets a sign-in chooses its kind (the owner's decision, 2026-12-04): a PIN of 4 to 8 digits, or a password of
// at least 8 characters with a letter. The obvious ones are refused either way, because every device of a shop keeps a
// copy of each sign-in's hash and those are tried first (security review 2026-11-26, finding 4).
void main() {
  group('a PIN', () {
    test('is 4 to 8 digits, nothing else', () {
      for (final good in ['2580', '73915', '8204617', '19283746']) {
        expect(passwordProblem(good, kind: SignInKind.pin), isNull, reason: good);
      }
      for (final bad in ['258', '192837465', '25a8', '25 80', '', '२५८०']) {
        expect(passwordProblem(bad, kind: SignInKind.pin), 'A PIN must be 4 to 8 digits.', reason: bad);
      }
    });

    test('may not be the same digit throughout or a straight run', () {
      for (final obvious in ['0000', '7777', '1234', '4321', '0123', '98765', '12345678', '87654321']) {
        expect(passwordProblem(obvious, kind: SignInKind.pin), contains('too easy to guess'), reason: obvious);
      }
      // Near misses are allowed: only exact runs and repeats are refused.
      for (final fine in ['1235', '1243', '0001', '2468', '1122']) {
        expect(passwordProblem(fine, kind: SignInKind.pin), isNull, reason: fine);
      }
    });
  });

  group('a password', () {
    test('is at least 8 characters with a letter', () {
      expect(passwordProblem('mango7', kind: SignInKind.password), 'A password must be at least 8 characters.');
      expect(passwordProblem('20261204', kind: SignInKind.password), 'A password needs at least one letter. For numbers only, choose PIN.');
      expect(passwordProblem('long-password', kind: SignInKind.password), isNull);
      expect(passwordProblem('mango-tree-7', kind: SignInKind.password), isNull);
    });

    test('may not be one of the most common passwords, in any case', () {
      for (final common in ['password', 'Password1', 'QWERTY123', 'admin123', 'NexaPOS123', 'iloveyou']) {
        expect(passwordProblem(common, kind: SignInKind.password), contains('most common'), reason: common);
      }
    });

    test('may not be or contain the username', () {
      expect(passwordProblem('wanjiku2026', kind: SignInKind.password, username: 'Wanjiku'), 'The password cannot contain the username.');
      expect(passwordProblem('ownerowner', kind: SignInKind.password, username: 'ownerowner'), 'The password cannot contain the username.');
      // A very short username is not looked for inside the password (it would refuse ordinary words).
      expect(passwordProblem('mangoes-ripe', kind: SignInKind.password, username: 'an'), isNull);
    });
  });

  test('a sign-in typed without saying its kind is judged by what it is: digits only is a PIN', () {
    expect(signInKindOf('2580'), SignInKind.pin);
    expect(signInKindOf('mango-tree-7'), SignInKind.password);
    expect(signInKindOf('25a8'), SignInKind.password);
  });

  group('AuthService applies the rules to every new sign-in, for every role', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    late AppDatabase db;
    late AuthService auth;

    setUp(() {
      installFakeSecureStorage();
      db = AppDatabase(NativeDatabase.memory());
      final repo = UserRepositoryImpl(db, db.usersDao, SyncMetadataService(db), FixedClock(DateTime.utc(2026, 12, 4, 9)), UuidIdGenerator());
      auth = AuthService(repo, UuidIdGenerator());
    });
    tearDown(() => db.close());

    String? failure<T>(Result<T> result) => result.when(ok: (_) => null, failure: (m) => m);
    Future<bool> signsIn(String username, String secret) async =>
        (await auth.login(username, secret)).when(ok: (_) => true, failure: (_) => false);

    test('creating an account with a PIN or a password, the owner included', () async {
      expect(failure(await auth.createUser(name: 'Owner', username: 'owner', password: '1234', role: UserRole.admin, signInKind: SignInKind.pin)),
          contains('too easy to guess'));
      expect(failure(await auth.createUser(name: 'Till', username: 'till', password: 'short', role: UserRole.cashier, signInKind: SignInKind.password)),
          'A password must be at least 8 characters.');
      expect(await auth.getAllUsers(), isEmpty, reason: 'a refused account must not be created');

      expect(failure(await auth.createUser(name: 'Owner', username: 'owner', password: '2580', role: UserRole.admin, signInKind: SignInKind.pin)), isNull);
      expect(failure(await auth.createUser(name: 'Till', username: 'till', password: 'mango-tree-7', role: UserRole.cashier, signInKind: SignInKind.password)), isNull);
      expect(await signsIn('owner', '2580'), isTrue);
      expect(await signsIn('till', 'mango-tree-7'), isTrue);
    });

    test('the kind chosen is what counts: digits typed as a password are refused', () async {
      expect(failure(await auth.createUser(name: 'Mary', username: 'mary', password: '73915264', role: UserRole.manager, signInKind: SignInKind.password)),
          contains('needs at least one letter'));
      // Said nothing about the kind: digits only are taken as a PIN.
      expect(failure(await auth.createUser(name: 'Mary', username: 'mary', password: '73915264', role: UserRole.manager)), isNull);
    });

    test('changing a sign-in while editing, and a support reset', () async {
      final made = await auth.createUser(name: 'Mary', username: 'mary', password: 'mango-tree-7', role: UserRole.manager);
      final mary = made.when(ok: (u) => u, failure: (m) => throw StateError(m));
      final before = mary.passwordHash;
      expect(failure(await auth.updateUser(id: mary.id, name: 'Mary', username: 'mary', role: UserRole.manager, newPassword: '9876', signInKind: SignInKind.pin)),
          contains('too easy to guess'));
      expect(failure(await auth.updateUser(id: mary.id, name: 'Mary', username: 'mary', role: UserRole.manager, newPassword: 'marypass', signInKind: SignInKind.password)),
          'The password cannot contain the username.');
      // Leaving it blank keeps the current one, whatever it is.
      expect(failure(await auth.updateUser(id: mary.id, name: 'Mary W', username: 'mary', role: UserRole.manager, newPassword: '')), isNull);
      expect((await auth.getAllUsers()).single.passwordHash, before);

      expect(failure(await auth.updateUser(id: mary.id, name: 'Mary W', username: 'mary', role: UserRole.manager, newPassword: '4071', signInKind: SignInKind.pin)), isNull);
      expect(await signsIn('mary', '4071'), isTrue);
      expect(failure(await auth.resetUserPassword(mary.id, 'password')), contains('most common'));
      expect(failure(await auth.resetUserPassword(mary.id, '1111')), contains('too easy to guess'));
      expect(failure(await auth.resetUserPassword(mary.id, 'river-stone-4')), isNull);
      expect(await signsIn('mary', 'river-stone-4'), isTrue);
    });
  });
}
