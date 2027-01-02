// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;

import 'clients.dart';
import 'web.dart';

/// A text made safe to stand in a page's text or attribute: names given by a
/// client, a binder or the owner are never markup.
String escaped(String text) => const HtmlEscape().convert(text);

/// A saved or given name for a page: one line without hidden characters.
String shownName(String name, {String fallback = 'Without a name'}) {
  final clean = cleanName(name);
  return escaped(clean.isEmpty ? fallback : clean);
}

/// The owner's pages: no script, no frame, nothing loaded from anywhere.
///
/// [body] is markup, its values [escaped]. A form may lead to this server and to
/// [formTarget], the origin a consent's answer goes to: browsers apply the rule
/// to the redirect after it too.
Reply ownerPage(String title, String body, {int status = 200, String? formTarget, Map<String, String> headers = const {}}) => Reply.page(
  '<!doctype html>\n<html lang="en"><head><meta charset="utf-8">'
  '<meta name="viewport" content="width=device-width, initial-scale=1">'
  '<title>${escaped(title)} - Noted</title><style>$_style</style></head>'
  '<body><main><h1>${escaped(title)}</h1>\n$body\n</main></body></html>\n',
  status: status,
  headers: {
    'content-security-policy':
        "default-src 'none'; style-src 'sha256-$_styleHash'; form-action 'self'${formTarget == null ? '' : ' $formTarget'}; "
        "frame-ancestors 'none'; base-uri 'none'",
    ...headers,
  },
);

/// The hidden fields of a form.
String hiddenFields(Map<String, String> fields) =>
    [for (final f in fields.entries) '<input type="hidden" name="${escaped(f.key)}" value="${escaped(f.value)}">'].join();

/// The owner key's field.
const String ownerKeyField =
    '<label for="owner_key">Owner key</label>'
    '<input id="owner_key" name="owner_key" type="password" autocomplete="current-password" required autofocus>'
    '<p class="muted">The owner key was shown once, where this server was set up with "noted_connector init". '
    'If it is lost, "noted_connector replace-owner" gives a new one.</p>';

/// A time as pages show it. As HTML.
String shownTime(DateTime time) => '${shortTime(time)} (world time, not your local time)';

/// As [shownTime], where the page explains it elsewhere.
String shortTime(DateTime time) => '${time.toUtc().toIso8601String().substring(0, 16).replaceFirst('T', ' ')} UTC';

/// A message above a page's content.
String notice(String text) => '<p class="notice" role="alert">${escaped(text)}</p>';

final String _styleHash = base64.encode(sha256.convert(utf8.encode(_style)).bytes);

// The colours are the design system's (docs/design/tokens.json).
const String _style = '''
:root{color-scheme:light dark;--bg:#e0e7e7;--surface:#fbfdfb;--border:#bfcfca;--outline:#637c77;--text:#17312f;--muted:#435c58;--accent:#116a60;--on-accent:#fff;--warn:#915214;--error:#a52c31}
@media (prefers-color-scheme:dark){:root{--bg:#141c23;--surface:#27343d;--border:#485862;--outline:#95a7b1;--text:#f1f5f4;--muted:#bac8ce;--accent:#7cd3c6;--on-accent:#102b28;--warn:#ffd08a;--error:#ff9b96}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--text);font:16px/1.5 system-ui,sans-serif}
main{max-width:44rem;margin:0 auto;padding:1.5rem 1rem 3rem;overflow-wrap:anywhere}
a{color:var(--accent)}
h1{font-size:1.5rem;margin:0 0 1rem}
h2{font-size:1.15rem;margin:2rem 0 .5rem}
h3{font-size:1rem;margin:0}
section.card{background:var(--surface);border:1px solid var(--border);border-radius:8px;padding:1rem;margin:.75rem 0}
p{margin:.5rem 0}
code{white-space:nowrap}
.muted{color:var(--muted);font-size:.9rem}
.notice{border-left:4px solid var(--warn);padding:.5rem .75rem;background:var(--surface)}
.saved{border-left:4px solid var(--accent);padding:.5rem .75rem;background:var(--bg);scroll-margin-top:4rem}
dl{display:grid;grid-template-columns:max-content minmax(0,1fr);gap:.25rem 1rem;margin:.75rem 0}
dt{color:var(--muted)}
dd{margin:0}
label{display:block;margin:.5rem 0 .25rem}
input:not([type=hidden]),select{font:inherit;color:var(--text);background:var(--surface);border:1px solid var(--outline);border-radius:8px;padding:.5rem;min-height:2.75rem;max-width:100%}
input:not([type=hidden]){width:100%}
button{font:inherit;min-height:2.75rem;padding:.5rem 1rem;border-radius:6px;border:1px solid var(--outline);background:var(--surface);color:var(--text);cursor:pointer}
button.main{background:var(--accent);border-color:var(--accent);color:var(--on-accent)}
button.danger{background:var(--error);border-color:var(--error);color:var(--on-accent)}
details{margin:.5rem 0}
summary{cursor:pointer;padding:.6rem 0;color:var(--error)}
details form{margin:0 0 .75rem}
:focus-visible{outline:3px solid var(--accent);outline-offset:2px}
form{margin:.75rem 0}
.row{display:flex;flex-wrap:wrap;gap:.5rem;align-items:end}
.row>div{flex:1 1 12rem;min-width:0;overflow-wrap:anywhere}
.row label{margin-top:0}
details .row{align-items:center}
@media (max-width:30rem){dl{grid-template-columns:minmax(0,1fr);gap:0}dd{margin-bottom:.5rem}}
''';
