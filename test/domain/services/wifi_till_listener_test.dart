import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/domain/services/wifi_till_inbox.dart';
import 'package:nexapos_mobile/domain/services/wifi_till_listener.dart';
import 'package:nexapos_mobile/domain/services/wifi_till_listener_native.dart';

import '../../support/fake_secure_storage.dart';

/// The till phone sending to this device over the shop's Wi-Fi: what it is answered (answerTillPhone), and the real
/// listener on a real socket.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const key = 'nwk_000102030405060708090a0b0c0d0e0f1011121314151617';
  const paid = 'UKJ1ABC2DE Confirmed. You have received Ksh100.00 from JOHN DOE 0712345678 on 6/12/26 at 10:15 AM';
  final now = DateTime.utc(2026, 12, 6, 10, 16);

  test('the signature and the key\'s public name are the ones the Android app makes (WifiTillSenderTest.kt)', () {
    expect(wifiTillSignature(key, 'MPESA', 'UKJ1ABC2DE Confirmed. Ksh100.00 received from JOHN DOE'),
        '978e81d07b89b1b144a939a0c5674c9b7a50317adb8cab51faf099759664a4a5');
    expect(wifiTillSignature(key, '', 'test'), '536e716600c4f1762be296483c11b3c242375080c07500cd30d86b022dac1d1d');
    expect(
      wifiTillSignature(key, 'Equity Bank', 'Confirmed. KES. 1.00 from Jane Wanjiku received Ref. UKK3R41OJA'),
      '2df34b449372eff1a29679c9f9301eeddd0fa972514d308ffae2fa03a9f30c65',
    );
    expect(wifiTillKeyId(key), '0cdeb188');
  });

  test('a new key is 192 random bits after "nwk_", and only such a text is a key', () {
    final made = {for (var i = 0; i < 20; i++) newWifiTillKey()};
    expect(made, hasLength(20));
    for (final k in made) {
      expect(isWifiTillKey(k), isTrue, reason: k);
    }
    expect(isWifiTillKey('npk_${'a' * 48}'), isFalse);
    expect(isWifiTillKey('nwk_${'A' * 48}'), isFalse);
    expect(wifiTillSetupLink(key: key, address: '192.168.1.10:47825'),
        'https://nexapos.cc/lite/phone.html#w=$key&a=192.168.1.10:47825');
  });

  group('what the till phone is answered', () {
    late WifiTillInbox inbox;
    setUp(() => inbox = WifiTillInbox(storage: MemoryWifiTillInboxStorage(), now: () => now));

    Future<({int status, String contentType, String body, WifiTillPhoneMessage? message})> send(
      Object body, {
      String method = 'POST',
      String path = '/payment',
    }) =>
        answerTillPhone(
          key: key,
          inbox: inbox,
          method: method,
          path: path,
          body: body is String ? utf8.encode(body) : utf8.encode(jsonEncode(body)),
          now: now,
        );

    test('an iPhone Shortcut: the key, in any case of field name', () async {
      final answer = await send({'Key': key, 'TEXT ': paid, 'Sender': 'MPESA'});
      expect(answer.status, 200);
      expect(jsonDecode(answer.body), {'success': true, 'recorded': true, 'reason': 'recorded'});
      expect(answer.message!.answer, 'recorded');
      expect(answer.message!.code, 'UKJ1ABC2DE');
      expect(await inbox.list(), hasLength(1));
    });

    test('a form instead of JSON works the same', () async {
      final answer = await send('key=$key&text=${Uri.encodeQueryComponent(paid)}&sender=MPESA');
      expect(jsonDecode(answer.body)['reason'], 'recorded');
    });

    test('the Android app: signed, the key never sent', () async {
      final answer = await send({'text': paid, 'sender': 'MPESA', 'sig': wifiTillSignature(key, 'MPESA', paid)});
      expect(jsonDecode(answer.body)['reason'], 'recorded');
    });

    test('a wrong key or signature is refused, and nothing is kept', () async {
      for (final body in [
        {'key': 'nwk_${'f' * 48}', 'text': paid, 'sender': 'MPESA'},
        {'text': paid, 'sender': 'MPESA', 'sig': wifiTillSignature('nwk_${'f' * 48}', 'MPESA', paid)},
        // Signed for another sender: the sender cannot be changed on the way.
        {'text': paid, 'sender': 'MPESA', 'sig': wifiTillSignature(key, 'Safaricom', paid)},
        {'text': paid, 'sender': 'MPESA'},
      ]) {
        final answer = await send(body);
        expect(answer.status, 401, reason: '$body');
        expect(jsonDecode(answer.body)['reason'], 'bad_key');
        expect(answer.message!.answer, 'bad_key');
      }
      expect(await inbox.list(), isEmpty);
    });

    test('a test checks the address and key and passes nothing on', () async {
      final answer = await send({'text': 'test', 'sender': '', 'sig': wifiTillSignature(key, '', 'test'), 'test': true});
      expect(answer.status, 200);
      expect(jsonDecode(answer.body), {'success': true, 'test': true});
      expect(answer.message!.answer, 'test');
      expect(await inbox.list(), isEmpty);
      expect(inbox.senderCheck, isFalse);
    });

    test('how each message came is kept with it: key or signature, the kind of program, the address', () async {
      final storage = MemoryWifiTillInboxStorage();
      final kept = WifiTillInbox(storage: storage, now: () => now);
      const paid2 = 'UKJ1ABC2DF Confirmed. You have received Ksh250.00 from JANE ROE 0722000111 on 6/12/26 at 10:20 AM';
      await answerTillPhone(
        key: key,
        inbox: kept,
        method: 'POST',
        path: '/payment',
        body: utf8.encode(jsonEncode({'key': key, 'text': paid, 'sender': 'MPESA'})),
        now: now,
        remoteAddress: '192.168.1.23',
        userAgent: 'BackgroundShortcutRunner/3607.0.2 CFNetwork/1568.100.1 Darwin/24.0.0',
      );
      await answerTillPhone(
        key: key,
        inbox: kept,
        method: 'POST',
        path: '/payment',
        body: utf8.encode(jsonEncode({'text': paid2, 'sender': 'MPESA', 'sig': wifiTillSignature(key, 'MPESA', paid2)})),
        now: now,
        remoteAddress: '192.168.1.24',
      );
      final rows = (jsonDecode(storage.data!)['rows'] as List).cast<Map<String, dynamic>>();
      expect({for (final row in rows) row['code']: row['source']}, {
        'UKJ1ABC2DE': {'kind': 'key', 'agent': 'iPhone', 'address': '192.168.1.23'},
        'UKJ1ABC2DF': {'kind': 'app', 'agent': '', 'address': '192.168.1.24'},
      });
    });

    test('the kind of program, from its User-Agent: what does not change with every update', () {
      expect(wifiTillAgent(null), '');
      expect(wifiTillAgent('  '), '');
      expect(wifiTillAgent('BackgroundShortcutRunner/3607.0.2 CFNetwork/1568.100.1 Darwin/24.0.0'), 'iPhone');
      expect(wifiTillAgent('Shortcuts/3607.0.2 CFNetwork/1568.100.1 Darwin/24.0.0'), 'iPhone');
      expect(wifiTillAgent('Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15'), 'a web browser');
      expect(wifiTillAgent('Dalvik/2.1.0 (Linux; U; Android 14)'), 'Android');
      expect(wifiTillAgent('okhttp/4.12.0'), 'Android');
      expect(wifiTillAgent('curl/8.4.0'), 'curl');
      expect(wifiTillAgent('python-requests/2.31.0'), 'Python');
      expect(wifiTillAgent('PowerShell/7.4'), 'PowerShell');
      expect(wifiTillAgent('Dart/3.9 (dart:io)'), 'Dart');
      expect(wifiTillAgent('<script>'), 'another program');
    });

    test('the inbox\'s refusals carry its status and words', () async {
      final answer = await send({'key': key, 'text': 'x' * 1601, 'sender': 'MPESA'});
      expect(answer.status, 422);
      expect(jsonDecode(answer.body)['reason'], 'too_long');
    });

    test('no text, something that is not JSON, too much, another address or method', () async {
      expect((await send({'key': key, 'text': '  '})).status, 422);
      expect((await send('{"key": [')).status, 422);
      expect((await send('x' * (wifiTillMaxBody + 1))).status, 422);
      expect((await send({'key': key}, path: '/other')).status, 404);
      expect((await send({'key': key}, method: 'GET')).status, 405);
      final home = await send('', method: 'GET', path: '/');
      expect(home.status, 200);
      expect(home.body, contains('NexaPOS is receiving M-Pesa payments'));
      expect(home.body, isNot(contains(key)));
    });
  });

  group('the listener on a real socket', () {
    late Directory directory;
    late NativeWifiTillListener listener;
    late int port;

    setUp(() async {
      installFakeSecureStorage();
      directory = await Directory.systemTemp.createTemp('wifi_till_test');
      final free = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      port = free.port;
      await free.close();
      listener = NativeWifiTillListener(
        secure: const FlutterSecureStorage(),
        directory: () async => directory,
        port: port,
        now: () => now,
      );
    });

    tearDown(() async {
      await listener.disable();
      listener.dispose();
      await directory.delete(recursive: true);
    });

    /// One request over a plain socket, as the Android app sends it; the whole answer.
    Future<String> post(Map<String, Object?> body) async {
      final socket = await Socket.connect(InternetAddress.loopbackIPv4, port, timeout: const Duration(seconds: 3));
      final payload = utf8.encode(jsonEncode(body));
      socket.add(utf8.encode('POST /payment HTTP/1.1\r\nHost: 127.0.0.1:$port\r\nContent-Type: application/json\r\n'
          'Content-Length: ${payload.length}\r\nConnection: close\r\n\r\n'));
      socket.add(payload);
      await socket.flush();
      final answer = await utf8.decoder.bind(socket).join().timeout(const Duration(seconds: 5));
      socket.destroy();
      return answer;
    }

    test('off until turned on; on, it takes the phone\'s messages, keeps them in a file, and survives a restart', () async {
      await listener.startIfEnabled();
      expect(listener.enabled, isFalse);
      expect(listener.listening, isFalse);
      expect(await listener.inboxInUse(), isFalse);

      await listener.enable();
      expect(listener.enabled, isTrue);
      expect(listener.listening, isTrue);
      expect(isWifiTillKey(listener.key!), isTrue);
      final key = listener.key!;

      final answer = await post({'text': paid, 'sender': 'MPESA', 'sig': wifiTillSignature(key, 'MPESA', paid)});
      expect(answer, startsWith('HTTP/1.1 200'));
      expect(answer.toLowerCase(), contains('content-length: '), reason: 'never sent in chunks');
      expect(answer, endsWith('{"success":true,"recorded":true,"reason":"recorded"}'));
      expect(listener.recentMessages.single.answer, 'recorded');
      final file = File('${directory.path}${Platform.pathSeparator}wifi_till_inbox.json');
      expect(file.readAsStringSync(), contains('UKJ1ABC2DE'));
      // Where it came from, as the socket saw it (the Android app sends no User-Agent).
      expect((jsonDecode(file.readAsStringSync())['rows'] as List).single['source'],
          {'kind': 'app', 'agent': '', 'address': '127.0.0.1'});

      // A second write moves the new file over the old one.
      await listener.inbox.archive(code: 'UKJ1ABC2DE');
      expect(directory.listSync().map((f) => f.uri.pathSegments.last), ['wifi_till_inbox.json']);

      // The app opened again: the setting, the key and the inbox are still there.
      final reopened = NativeWifiTillListener(
        secure: const FlutterSecureStorage(),
        directory: () async => directory,
        port: port,
        now: () => now,
      );
      await listener.disable();
      await listener.enable();
      await listener.disable();
      await reopened.startIfEnabled();
      expect(reopened.enabled, isFalse, reason: 'turned off last');
      await reopened.enable();
      expect(reopened.key, key, reason: 'turning on again keeps the key: no new phone setup');
      expect(await reopened.inbox.list(), hasLength(1));
      expect(await reopened.inboxInUse(), isTrue);
      await reopened.disable();
      reopened.dispose();
    });

    test('a new key: the old one is refused at once', () async {
      await listener.enable();
      final old = listener.key!;
      await listener.replaceKey();
      expect(listener.key, isNot(old));
      final answer = await post({'text': paid, 'sender': 'MPESA', 'sig': wifiTillSignature(old, 'MPESA', paid)});
      expect(answer, startsWith('HTTP/1.1 401'));
      expect(listener.recentMessages.first.answer, 'bad_key');
    });

    test('turned off, nothing listens', () async {
      await listener.enable();
      await listener.disable();
      expect(listener.listening, isFalse);
      await expectLater(
        Socket.connect(InternetAddress.loopbackIPv4, port, timeout: const Duration(seconds: 2)),
        throwsA(isA<SocketException>()),
      );
    });

    test('a phone asking where it is gets the port and the key\'s public name - never the key', () async {
      await listener.enable();
      final udp = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      final reply = Completer<String>();
      udp.listen((event) {
        if (event != RawSocketEvent.read) return;
        final datagram = udp.receive();
        if (datagram != null && !reply.isCompleted) reply.complete(utf8.decode(datagram.data));
      });
      udp.send(utf8.encode('nexapos-till?'), InternetAddress.loopbackIPv4, port);
      final text = await reply.future.timeout(const Duration(seconds: 3));
      udp.close();
      expect(jsonDecode(text), {'nexapos': 'till', 'port': port, 'kid': wifiTillKeyId(listener.key!)});
      expect(text, isNot(contains(listener.key!)));
    });

    test('the port taken by another program: said plainly, not listening', () async {
      final squatter = await HttpServer.bind(InternetAddress.anyIPv4, port);
      try {
        await listener.enable();
        expect(listener.enabled, isTrue);
        expect(listener.listening, isFalse);
        expect(listener.error, contains('port $port'));
      } finally {
        await squatter.close(force: true);
      }
    });

    test('its addresses: no loopback and no address the network never gave', () async {
      final addresses = await listener.addresses();
      for (final a in addresses) {
        expect(a.address, isNot(startsWith('127.')));
        expect(a.address, isNot(startsWith('169.254.')));
      }
    });
  });
}
