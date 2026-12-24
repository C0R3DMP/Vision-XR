import '../core/apps.dart';
import '../core/window_manager.dart';
import '../shell/app_specs.dart';
import '../windows/web_window_options.dart';

/// The Browser, an Orion system app: a real
/// web view on the big 16:9 screen, the same size and place as YouTube's
/// (1.9 m wide at 2.6 m, 4 degrees above the gaze), with an address bar
/// ornament under it. Google is the search engine; a consent wall sends the
/// search to DuckDuckGo.
const String kBrowserId = 'browser';
const String kBrowserHome = 'https://www.google.com/';

/// The page in the window: the mobile layout at 640 x 360 CSS px (1920 x
/// 1080 device px at 480 dpi, three device px per CSS px). Chosen for
/// legibility in the eye buffer: on the big screen at its distance the
/// desktop layout at 960 CSS px draws a 14 px line at about 9 eye px,
/// under the 13 px floor the reels keep;
/// at 640 CSS px the same line is 1.5 times as large, about 13.5 eye px,
/// and Google, Wikipedia and most sites serve their mobile layout at that
/// width (one column, larger type).
const int kBrowserDpi = 480;

/// A URL from what the wearer said or typed: a URL as it is (https added),
/// a bare site name with a dot ("wikipedia.org") as a site, anything else a
/// search.
String browserTarget(String text, {bool duck = false}) {
  final t = text.trim();
  if (t.isEmpty) return kBrowserHome;
  final uri = Uri.tryParse(t);
  if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty) return t;
  if (!t.contains(' ') && RegExp(r'^[\w-]+(\.[\w-]+)+(/.*)?$').hasMatch(t)) return 'https://$t';
  return browserSearchUrl(t, duck: duck);
}

/// The results page for [query]: Google's, or DuckDuckGo's when Google
/// shows a consent wall.
String browserSearchUrl(String query, {bool duck = false}) => duck
    ? 'https://duckduckgo.com/?q=${Uri.encodeQueryComponent(query.trim())}'
    : 'https://www.google.com/search?q=${Uri.encodeQueryComponent(query.trim())}';

/// Google's consent wall (the EU's cookie choice) instead of its page.
bool isConsentWall(String? url, String? title) =>
    (url ?? '').contains('consent.google.') || (title ?? '').toLowerCase().contains('before you continue');

/// The Browser window, at [url] (the home page when null).
WindowSpec browserSpec({String? url}) => WebWindowOptions.attach(
      WindowSpec(
        id: kBrowserId,
        title: 'Browser',
        kind: WindowKind.web,
        url: url ?? kBrowserHome,
        appId: AppCatalog.browser.id,
        texturePx: kWideVideoTexture,
        widthM: kWideVideoWidthM,
        dpi: kBrowserDpi,
      ),
      const WebWindowOptions(
        pageScript: browserAgentScript,
        distanceM: kWideVideoDistanceM,
        raiseRad: kWideVideoRaiseRad,
      ),
    );

/// The script the assistant reads and acts through (installed at the start
/// of every page, and again by each tool call when it is missing):
/// `window.__orion.read()` lists the page's title, address, visible text and
/// its visible links, buttons and fields, numbered (the numbers stay on the
/// elements until the next read); `find(target)` finds one by its number,
/// by its text, or "search" (the page's search field); `show(el)` scrolls it
/// into view and outlines it for 350 ms, returning its centre in fractions of
/// the page's view; `focus(el)` puts the caret at the end of a field.
/// Password, one-time-code and payment fields are never focused for typing
/// and their values are never read.
const String browserAgentScript = r'''
(function(){
  if (window.__orion) return;
  function visible(el){
    var r = el.getBoundingClientRect();
    if (r.width < 4 || r.height < 4) return false;
    if (r.bottom < 0 || r.right < 0 || r.top > innerHeight || r.left > innerWidth) return false;
    var s = getComputedStyle(el);
    return s.visibility !== 'hidden' && s.display !== 'none' && s.opacity !== '0';
  }
  function secret(el){
    var t = (el.getAttribute('type') || '').toLowerCase();
    var a = (el.getAttribute('autocomplete') || '').toLowerCase();
    var n = ((el.getAttribute('name') || '') + ' ' + (el.id || '')).toLowerCase();
    return t === 'password' || /cc-|current-password|new-password|one-time-code/.test(a) || /card|cvv|cvc|iban|passw|passcode|pin\b/.test(n);
  }
  function kind(el){
    var tag = el.tagName.toLowerCase();
    if (tag === 'a') return 'link';
    if (tag === 'textarea') return 'field';
    if (tag === 'input') { var t = (el.type || 'text').toLowerCase(); return (t === 'button' || t === 'submit') ? 'button' : (t === 'checkbox' || t === 'radio') ? t : 'field'; }
    if (tag === 'select') return 'list';
    return 'button';
  }
  function label(el){
    var l = el.getAttribute('aria-label') || '';
    if (!l && (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA')) l = el.getAttribute('placeholder') || el.getAttribute('title') || el.name || '';
    if (!l) l = (el.innerText || el.value || '').trim();
    if (!l) { var img = el.querySelector && el.querySelector('img[alt]'); if (img) l = img.alt; }
    if (!l) l = el.getAttribute('title') || '';
    return l.replace(/\s+/g, ' ').trim().slice(0, 80);
  }
  var O = window.__orion = { els: [] };
  O.read = function(maxText){
    var sel = 'a[href], button, input:not([type=hidden]), textarea, select, [role=button], [role=link], [role=tab], [role=menuitem], [role=combobox]';
    var all = Array.prototype.slice.call(document.querySelectorAll(sel)).filter(visible);
    var old = document.querySelectorAll('[data-orion-n]');
    for (var i = 0; i < old.length; i++) old[i].removeAttribute('data-orion-n');
    O.els = all.slice(0, 60);
    var list = O.els.map(function(el, i){
      el.setAttribute('data-orion-n', String(i + 1));
      var e = { n: i + 1, kind: kind(el), label: label(el) };
      if (e.kind === 'field' && secret(el)) e.secure = true;
      if (el.tagName === 'A') e.href = (el.href || '').slice(0, 120);
      return e;
    });
    var text = (document.body ? document.body.innerText : '').replace(/\n{3,}/g, '\n\n').trim();
    var a = document.activeElement;
    return { title: document.title, url: location.href, text: text.slice(0, maxText || 4000), truncated: text.length > (maxText || 4000),
      elements: list, secureFocused: !!(a && secret(a)) };
  };
  function norm(s){ return (s || '').toLowerCase().replace(/\s+/g, ' ').trim(); }
  O.find = function(target){
    var t = String(target == null ? '' : target).trim();
    if (/^\d+$/.test(t)) {
      var el = document.querySelector('[data-orion-n="' + t + '"]') || O.els[parseInt(t, 10) - 1];
      return el || null;
    }
    if (norm(t) === 'search' || t === '') {
      var s = document.querySelector('textarea[name=q], input[name=q], input[type=search], [role=combobox], [role=searchbox]');
      if (s) return s;
      if (t === '') return document.activeElement !== document.body ? document.activeElement : null;
    }
    if (!O.els.length) O.read(0);
    var n = norm(t), best = null, score = 0;
    O.els.forEach(function(el){
      var l = norm(label(el));
      if (!l) return;
      var s = l === n ? 3 : l.indexOf(n) === 0 ? 2 : l.indexOf(n) >= 0 ? 1 : 0;
      if (s > score) { score = s; best = el; }
    });
    return best;
  };
  O.show = function(el){
    el.scrollIntoView({ block: 'center', inline: 'center' });
    var r = el.getBoundingClientRect();
    var box = document.createElement('div');
    box.style.cssText = 'position:fixed;z-index:2147483647;pointer-events:none;border:3px solid #a8ccd8;border-radius:8px;' +
      'box-shadow:0 0 0 3px rgba(168,204,216,.35);left:' + (r.left - 4) + 'px;top:' + (r.top - 4) + 'px;width:' + (r.width + 2) + 'px;height:' + (r.height + 2) + 'px;';
    document.documentElement.appendChild(box);
    setTimeout(function(){ box.remove(); }, 350);
    return { x: Math.min(1, Math.max(0, (r.left + r.width / 2) / innerWidth)), y: Math.min(1, Math.max(0, (r.top + r.height / 2) / innerHeight)),
      kind: kind(el), label: label(el), secure: secret(el) };
  };
  O.focus = function(el){
    if (secret(el)) return 'secure';
    el.focus();
    try { var v = el.value || ''; el.setSelectionRange(v.length, v.length); } catch (_) {}
    return 'ok';
  };
})();
''';

/// One call of the agent: installs it when missing and runs [expr] (an
/// expression over `O`, the agent), returning its JSON.
String browserAgentCall(String expr) => '(function(){$browserAgentScript; var O = window.__orion; return JSON.stringify($expr);})()';
