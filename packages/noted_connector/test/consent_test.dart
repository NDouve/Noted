// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/authority.dart';
import 'package:noted_connector/src/clients.dart';

import 'support/bench.dart';

void main() {
  late Bench bench;
  late Browser browser;
  setUp(() async {
    bench = await Bench.start();
    browser = Browser(bench);
  });
  tearDown(() => bench.dispose());

  Map<String, String> signIn(Answer page, {String? key}) => {
    'transaction': page.field('transaction'),
    'csrf': page.field('csrf'),
    'action': 'sign_in',
    'owner_key': key ?? bench.ownerKey,
  };
  Map<String, String> press(Answer page, String action) => {
    'transaction': page.field('transaction'),
    'csrf': page.field('csrf'),
    'revision': page.field('revision'),
    'action': action,
  };
  int connections() => bench.store.state.connections.length;

  test('says who asks, who confirms it, where the answer goes, when it was asked, and what to do with a sent link', () async {
    final page = await browser.get(Client(bench).target());
    expect(page.status, 200);
    for (final says in [
      '<dd>Claude</dd>', '<dd>client.example.com</dd>', '<dd>claude.ai</dd>', '2026-12-24 10:00 UTC', //
      'Allow this only if you started connecting in Claude yourself, just now. If someone sent you this link, choose Deny',
    ]) {
      expect(page.body, contains(says));
    }
    expect(page.body, isNot(contains('Trips')), reason: 'binders are named to the owner only');
  });

  test('a client that registered itself is shown as confirmed by nobody, and the risk of this computer is said', () async {
    final id =
        (await bench.postJson('/register', {
              'client_name': 'Claude',
              'redirect_uris': ['http://localhost/callback'],
            })).json['client_id']!
            as String;
    final page = await browser.get(Client(bench, id: id, redirect: 'http://localhost:5000/callback').target());
    expect(page.body, contains('Name not verified: the app gave it itself.'));
    expect(page.body, contains('another program here could take the answer'));
  });

  test('shows the owner exactly what the AI gets, and gives that', () async {
    bench.store.change('default', {'binder': 'b1', 'folder': 'b1/Trips', 'permission': 'readAndFile'});
    bench.store.change('default', {'binder': 'b2', 'folder': 'b2/Taxes', 'permission': 'read'});
    bench.store.change('bind', {'binder': 'b2', 'salt': 's', 'hash': 'h', 'fallback': 'nothing'});
    final page = await browser.post('/authorize', signIn(await browser.get(Client(bench).target())));
    expect(page.body, contains('<li>Trips: read and file to its inbox</li>'));
    expect(page.body, contains('<li>Taxes: read, only in chats with your project phrase</li>'));
    expect((await browser.post('/authorize', press(page, 'allow'))).status, 303);
    expect(bench.store.state.connections.values.single.grants.keys, ['b1', 'b2']);
  });

  test('a name that is cut says so, and stays within its length', () {
    expect(cleanName('a' * 60), 'a' * 60);
    expect(cleanName('a' * 61), '${'a' * 59}\u2026');
    expect(cleanName('${'a' * 58} ${'b' * 9}'), '${'a' * 58}\u2026');
    expect(cleanName(cleanName('a' * 99)), cleanName('a' * 99));
  });

  test('explains a project phrase where one counts, and names a binder that can\'t be read', () async {
    bench.store.change('default', {'binder': 'b1', 'folder': 'b1/Trips', 'name': 'Trips', 'permission': 'read'});
    Future<Answer> asked() async => browser.post('/authorize', signIn(await browser.get(Client(bench).target())));
    expect((await asked()).body, isNot(contains('project phrase')));
    bench.store.change('bind', {'binder': 'b1', 'salt': 's', 'hash': 'h', 'fallback': 'nothing'});
    bench.binderFolder('Trips').deleteSync(recursive: true);
    final body = (await browser.get(Client(bench).target())).body;
    expect(body, contains('A project phrase is a text you make up'));
    expect(body, contains('<li>Trips (can&#39;t be read now): read'));
  });

  group('a binder with two folders:', () {
    setUp(() => bench.store.change('default', {'binder': 'b1', 'folder': 'b1/Trips', 'permission': 'read'}));
    Future<Answer> asked() async => browser.post('/authorize', signIn(await browser.get(Client(bench).target())));

    test('the page names the folder that is read, not a copy', () async {
      bench.putBinder('b1', 'Zeta', folder: 'Zeta');
      expect((await asked()).body, allOf(contains('<li>Trips: read</li>'), isNot(contains('Zeta'))));
    });

    test('neither is read, so the page says so and allows nothing', () async {
      bench.binderFolder('Trips').renameSync('${bench.root}/Trips A');
      bench.putBinder('b1', 'Zeta', folder: 'Trips B');
      final page = await asked();
      expect(page.body, contains('Two folders hold this binder, so it can&#39;t be given: Trips A, Trips B.'));
      expect('folders hold'.allMatches(page.body), hasLength(1), reason: 'said once');
      expect(page.body, allOf(contains('move the other out of it, and load this page again.'), isNot(contains('the others'))));
      expect(page.body, isNot(contains('value="allow"')));
      expect((await browser.post('/authorize', press(page, 'allow'))).status, 409);
      expect(connections(), 0);
    });

    test('the second comes while the page is shown: nothing is allowed until it was shown again', () async {
      bench.binderFolder('Trips').renameSync('${bench.root}/Trips A');
      final page = await asked();
      expect(page.body, contains('<li>Trips: read. Allowed in Trips. Now in Trips A. Reading only here.</li>'));
      bench.putBinder('b1', 'Zeta', folder: 'Trips B');
      final again = await browser.post('/authorize', press(page, 'allow'));
      expect((again.status, connections()), (409, 0));
      expect(again.body, contains('Two folders hold this binder'));
    });
  });

  test('nothing is allowed while the binder folders are changing', () async {
    bench.store.change('default', {'binder': 'b1', 'folder': 'b1/Trips', 'permission': 'read'});
    final shown = await browser.post('/authorize', signIn(await browser.get(Client(bench).target())));
    bench.storage.settled = false;
    final again = await browser.post('/authorize', press(shown, 'allow'));
    expect((again.status, connections()), (409, 0));
    expect(again.body, contains('The binder folders are changing just now'));
    expect(again.body, isNot(contains('value="allow"')));
    bench.storage.settled = true;
    final still = await browser.get(Client(bench).target());
    expect((await browser.post('/authorize', press(still, 'allow'))).status, 303);
  });

  test('settings changed since the page was shown: nothing is given, and the page is shown again', () async {
    final page = await browser.post('/authorize', signIn(await browser.get(Client(bench).target())));
    bench.store.change('default', {'binder': 'b2', 'folder': 'b2/Taxes', 'permission': 'read'});
    final again = await browser.post('/authorize', press(page, 'allow'));
    expect((again.status, connections()), (409, 0));
    expect(again.body, contains('Taxes'));
    expect((await browser.post('/authorize', press(again, 'allow'))).status, 303);
  });

  test('Deny makes no connection and tells the client so', () async {
    final to = await Client(bench).consent(browser, action: 'deny');
    expect(to.queryParameters, {'error': 'access_denied', 'state': 'state-1'});
    expect(connections(), 0);
  });

  test('a GET never allows anything, signed in or not', () async {
    await Client(bench).consent(browser, action: 'deny');
    final page = await browser.get('${Client(bench).target()}&action=allow&owner_key=x');
    expect((page.status, connections()), (200, 0));
  });

  test('one answer per request: a second press gives nothing', () async {
    final page = await browser.post('/authorize', signIn(await browser.get(Client(bench).target())));
    final both = await Future.wait([browser.post('/authorize', press(page, 'allow')), browser.post('/authorize', press(page, 'allow'))]);
    expect(both.map((a) => a.status), unorderedEquals([303, anyOf(400, 403)]));
    expect(connections(), 1);
  });

  test('a wrong key, another browser, no cookie and a used or made-up form value allow nothing', () async {
    final page = await browser.get(Client(bench).target());
    final wrong = await browser.post('/authorize', signIn(page, key: 'wrong'));
    expect(wrong.status, 403);
    expect(wrong.body, contains('That isn&#39;t the owner key.'));
    expect(browser.cookies.keys, isNot(contains('__Host-owner')));

    final noForm = await browser.post('/authorize', {...signIn(page), 'csrf': 'x'});
    expect((noForm.status, noForm.body.contains('had expired')), (403, true), reason: 'the right key without the form\'s value');
    expect(browser.cookies.keys, isNot(contains('__Host-owner')));

    // The page's own values in another browser: an attacker's request, the owner's click.
    final other = Browser(bench);
    await other.get(Client(bench).target());
    expect((await other.post('/authorize', signIn(page))).status, 400);
    expect((await Browser(bench).post('/authorize', signIn(page))).status, 400);

    final signedIn = await browser.post('/authorize', signIn(page));
    expect((await browser.post('/authorize', {...press(signedIn, 'allow'), 'csrf': 'x'})).status, 403);
    final without = Browser(bench)..cookies['__Host-visit'] = browser.cookies['__Host-visit']!;
    expect((await without.post('/authorize', press(signedIn, 'allow'))).status, 403);
    expect(connections(), 0);
    expect((await browser.post('/authorize', press(signedIn, 'allow'))).status, 303);
  });

  test('a signed-in form value works once', () async {
    final page = await browser.post('/authorize', signIn(await browser.get(Client(bench).target())));
    final second = await browser.get(Client(bench).target());
    expect((await browser.post('/authorize', press(page, 'deny'))).status, 303);
    expect((await browser.post('/authorize', {...press(second, 'allow'), 'csrf': page.field('csrf')})).status, 403);
    expect(connections(), 0);
  });

  test('the owner\'s session lasts thirty minutes whatever is done, and signing in changes its cookie', () async {
    final signedIn = await browser.post('/authorize', signIn(await browser.get(Client(bench).target())));
    final cookie = browser.cookies['__Host-owner'];
    bench.now = bench.now.add(const Duration(minutes: 20));
    expect((await browser.get(Client(bench).target())).body, isNot(contains('owner_key')));
    bench.now = bench.now.add(const Duration(minutes: 10));
    expect((await browser.post('/authorize', press(signedIn, 'allow'))).status, 403);
    expect(connections(), 0);
    final page = await browser.get(Client(bench).target());
    expect(page.body, contains('owner_key'));
    await browser.post('/authorize', signIn(page));
    expect(browser.cookies['__Host-owner'], isNot(cookie));
  });

  test('cookies are for this host over HTTPS, out of a script\'s reach, and not sent with other sites\' forms', () async {
    final page = await browser.get(Client(bench).target());
    final signedIn = await browser.post('/authorize', signIn(page));
    for (final set in [...page.headers['set-cookie']!, ...signedIn.headers['set-cookie']!]) {
      expect(set, matches(RegExp(r'^__Host-(visit|owner)=[A-Za-z0-9_-]{43}; Path=/; Secure; HttpOnly; SameSite=Lax$')));
    }
  });

  test('signing in again ends the session the browser had', () async {
    final page = await browser.get(Client(bench).target());
    await browser.post('/authorize', signIn(page));
    final before = browser.cookies['__Host-owner']!;
    await browser.post('/authorize', signIn(page));
    Future<Answer> shownTo(String cookie) => (Browser(bench)..cookies['__Host-owner'] = cookie).get(Client(bench).target());
    expect((await shownTo(browser.cookies['__Host-owner']!)).body, isNot(contains('owner_key')));
    expect((await shownTo(before)).body, contains('owner_key'));
  });

  test('the page runs no script, can\'t be framed, and its form leads here and to the checked callback only', () async {
    final page = await browser.get(Client(bench, redirect: 'http://localhost:5000/callback').target());
    final policy = page.header('content-security-policy')!;
    expect(policy, startsWith("default-src 'none'; style-src 'sha256-"));
    expect(policy, contains("form-action 'self' http://localhost:5000;"));
    expect(policy, contains("frame-ancestors 'none'"));
    expect(page.body, isNot(contains('<script')));
    final bad = await browser.get(Client(bench).target({'redirect_uri': 'https://evil.example.com/cb'}));
    expect(bad.header('content-security-policy'), contains("form-action 'self';"));
  });

  test('names are text, whatever is in them', () async {
    bench.documents[clientId] = {
      'client_id': clientId,
      'client_name': '<script>x</script>" \u202eevil\u0000\n<b>',
      'redirect_uris': [claudeCallback],
    };
    bench.putBinder('b1', '<img src=x>', folder: 'Trips');
    bench.store.change('default', {'binder': 'b1', 'folder': 'b1/Trips', 'permission': 'read'});
    final page = await browser.post('/authorize', signIn(await browser.get(Client(bench).target())));
    expect(page.body, isNot(anyOf(contains('<script'), contains('<b>'), contains('<img'), contains('\u202e'), contains('\u0000'))));
    expect(page.body, contains('&lt;script&gt;'));
    expect(page.body, contains('&lt;img src=x&gt;'));
  });

  test('a callback the owner took away while the page was open gets nothing', () async {
    const callback = 'https://app.example.org/cb';
    bench.store.change('callback', {'uri': callback});
    bench.documents[clientId] = {
      'client_id': clientId,
      'client_name': 'App',
      'redirect_uris': [callback],
    };
    final client = Client(bench, redirect: callback);
    var page = await browser.post('/authorize', signIn(await browser.get(client.target())));
    expect(page.body, contains('started connecting in that app yourself'));
    bench.store.change('callback_removed', {'uri': callback});
    page = await browser.post('/authorize', press(page, 'allow'));
    page = await browser.post('/authorize', press(page, 'allow'));
    expect((page.status, page.header('location'), connections()), (400, null, 0));
  });

  test('waiting consents are bounded, and the oldest goes first', () async {
    final first = await browser.get(Client(bench).target());
    for (var i = 0; i < Authority.maxPending - 1; i++) {
      await browser.get(Client(bench).target());
    }
    expect((await browser.post('/authorize', signIn(first))).status, 200);
    final last = await browser.get(Client(bench).target());
    expect((await browser.post('/authorize', press(last, 'deny'))).status, 303);
    await browser.get(Client(bench).target());
    expect((await browser.post('/authorize', signIn(first))).status, 400);
  });
}
