// Writes website/changelog.html (bridge.olikab.com/changelog) from CHANGELOG.md, in the website's look.
// Run: swift scripts/make-changelog-page.swift [CHANGELOG.md] [website/changelog.html]
// Run it after every change to CHANGELOG.md and commit both: the website has no build step (Vercel serves
// website/ as it is), and `./build.sh --release` refuses a release whose committed page doesn't match.
//
// Only what CHANGELOG.md uses is understood: `## [version] - yyyy-mm-dd`, `### Section`, `- item`, plain
// paragraphs, and inline `code` and [links](url). Everything above the first version is for maintainers and
// left out.
import Foundation

let arguments = CommandLine.arguments.dropFirst()
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let input = arguments.first.map { URL(fileURLWithPath: $0) } ?? root.appendingPathComponent("CHANGELOG.md")
let output = arguments.dropFirst().first.map { URL(fileURLWithPath: $0) }
    ?? root.appendingPathComponent("website/changelog.html")

struct Release {
    var version: String
    var date: String
    var body: [String] = []
}

func escape(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
}

/// `code` and [text](url), on text that is escaped first, so nothing in an entry can become markup.
func inline(_ text: String) -> String {
    var html = escape(text)
    html = html.replacingOccurrences(of: "`([^`]+)`", with: "<code>$1</code>", options: .regularExpression)
    html = html.replacingOccurrences(of: #"\[([^\]]+)\]\(([^)\s]+)\)"#, with: "<a href=\"$2\">$1</a>",
                                     options: .regularExpression)
    return html
}

/// "16 December 2026": the month in words reads the same in every country.
func longDate(_ iso: String) -> String {
    let parse = DateFormatter()
    parse.locale = Locale(identifier: "en_US_POSIX")
    parse.timeZone = TimeZone(identifier: "UTC")
    parse.dateFormat = "yyyy-MM-dd"
    guard let date = parse.date(from: iso) else { return iso }
    let show = DateFormatter()
    show.locale = Locale(identifier: "en_GB")
    show.timeZone = parse.timeZone
    show.dateFormat = "d MMMM yyyy"
    return show.string(from: date)
}

let markdown = try String(contentsOf: input, encoding: .utf8)
var releases: [Release] = []
let heading = try NSRegularExpression(pattern: #"^## \[([^\]]+)\]\s*-\s*(\d{4}-\d{2}-\d{2})\s*$"#)
for line in markdown.components(separatedBy: .newlines) {
    let range = NSRange(line.startIndex..., in: line)
    if let match = heading.firstMatch(in: line, range: range) {
        releases.append(Release(version: String(line[Range(match.range(at: 1), in: line)!]),
                                date: String(line[Range(match.range(at: 2), in: line)!])))
    } else if !releases.isEmpty {
        releases[releases.count - 1].body.append(line)
    }
}
guard !releases.isEmpty else {
    FileHandle.standardError.write("No `## [version] - date` headings in \(input.path).\n".data(using: .utf8)!)
    exit(1)
}

func render(_ lines: [String]) -> String {
    var html: [String] = []
    var inList = false
    func closeList() { if inList { html.append("</ul>"); inList = false } }
    for raw in lines {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("### ") {
            closeList()
            let title = String(line.dropFirst(4))
            html.append("<h3 data-kind=\"\(escape(title.lowercased()))\">\(inline(title))</h3>")
        } else if line.hasPrefix("- ") {
            if !inList { html.append("<ul>"); inList = true }
            html.append("<li>\(inline(String(line.dropFirst(2))))</li>")
        } else if line.isEmpty {
            closeList()
        } else {
            closeList()
            html.append("<p>\(inline(line))</p>")
        }
    }
    closeList()
    return html.map { "      " + $0 }.joined(separator: "\n")
}

let sections = releases.map { release in
    let id = "v" + release.version
    return """
      <section class="release" id="\(escape(id))">
        <header class="when">
          <h2><a href="#\(escape(id))">\(escape(release.version))</a></h2>
          <time datetime="\(release.date)">\(longDate(release.date))</time>
        </header>
        <div class="what">
    \(render(release.body))
        </div>
      </section>
    """
}.joined(separator: "\n")

let page = """
<!doctype html>
<!-- Generated from CHANGELOG.md by scripts/make-changelog-page.swift: edit those, not this file. -->
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>What's new in Bridge</title>
<meta name="theme-color" content="#000000" media="(prefers-color-scheme: dark)">
<meta name="theme-color" content="#ffffff" media="(prefers-color-scheme: light)">
<meta name="description" content="Every Bridge release and what it changed, newest first. Bridge \(escape(releases[0].version)) is the latest.">
<link rel="canonical" href="https://bridge.olikab.com/changelog">
<meta property="og:title" content="What's new in Bridge">
<meta property="og:image" content="https://bridge.olikab.com/assets/og.jpg">
<meta property="og:url" content="https://bridge.olikab.com/changelog">
<link rel="alternate" type="application/atom+xml" title="Bridge releases" href="https://github.com/OLIKAB/bridge/releases.atom">
<link rel="icon" href="assets/favicon.svg?v=2" type="image/svg+xml">
<link rel="icon" href="assets/favicon-dark.png" sizes="64x64" media="(prefers-color-scheme: dark)">
<link rel="icon" href="assets/favicon-light.png" sizes="64x64" media="(prefers-color-scheme: light)">
<link rel="apple-touch-icon" href="assets/icon-256.png">
<style>
/* The front page's frame, night and type, on a page that scrolls. The front page's aurora is the horizon at the
   top; the still glow under it is what shows without WebGL. */
@font-face { font-family: "Geist"; font-style: normal; font-weight: 100 900; font-display: swap; src: url(fonts/geist-latin.woff2) format("woff2") }
:root {
  color-scheme: dark;
  --night: #050508; --ink: #f4f4f7; --soft: rgba(244,244,247,.6); --faint: rgba(244,244,247,.12);
  --mint: #4cf0b4; --violet: #9c8cff; --coral: #ffa070;
  --text: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Geist", ui-sans-serif, sans-serif;
  --display: -apple-system, BlinkMacSystemFont, "SF Pro Display", "Geist", ui-sans-serif, sans-serif;
}
* { box-sizing: border-box }
html { --frame: #000; background: var(--frame) }
@media (prefers-color-scheme: light) { html { --frame: #fff } }
body { margin: 0; padding: 12px; background: var(--frame); color: var(--ink); font-family: var(--text); -webkit-font-smoothing: antialiased }
a { color: inherit }
a:focus-visible { outline: 2px solid var(--violet); outline-offset: 4px; border-radius: 4px }
/* `clip`, not `hidden`: a box that hides its overflow becomes the scroll container of what's inside it, and the
   version numbers, which stay at the top while their version is read, stopped staying. */
.scene { position: relative; min-height: calc(100vh - 24px); border-radius: 22px; overflow: clip; isolation: isolate;
  background:
    radial-gradient(60% 340px at 22% -60px, rgba(76,240,180,.16), transparent 70%),
    radial-gradient(55% 380px at 55% -90px, rgba(156,140,255,.22), transparent 70%),
    radial-gradient(50% 320px at 85% -60px, rgba(255,160,112,.14), transparent 70%),
    var(--night) }
.scene::before { content: ""; position: absolute; inset: 0; z-index: 2; border-radius: inherit; border: 1px solid rgba(255,255,255,.11); pointer-events: none }
/* The aurora: the front page's sky in the top of the page only, fading into the night and drifting at half the
   speed of the text as it scrolls away. */
#sky { position: absolute; left: 0; top: 0; width: 100%; height: 640px; z-index: 0; display: block; pointer-events: none; will-change: transform, opacity;
  -webkit-mask-image: linear-gradient(#000 20%, transparent 90%); mask-image: linear-gradient(#000 20%, transparent 90%) }
.top, main, footer { position: relative; z-index: 1 }

.top { display: flex; justify-content: space-between; align-items: center; padding: 26px 28px 0; font-weight: 500; font-size: 15px; letter-spacing: -0.01em }
.mark { display: flex; align-items: center; gap: 9px; opacity: .9; text-decoration: none }
.mark:hover { opacity: 1 }
.mark svg { width: 20px; height: 20px }
.get { text-decoration: none; color: var(--soft) }
.get:hover { color: var(--ink) }

main { max-width: 760px; margin: 0 auto; padding: clamp(56px, 10vh, 104px) 28px 72px }
h1 { margin: 0; font-family: var(--display); font-weight: 600; font-size: clamp(34px, 5vw, 52px); letter-spacing: -0.035em; line-height: 1.06 }
.intro { margin: 14px 0 0; font-size: 16px; line-height: 1.5; color: var(--soft); max-width: 34em }

/* Each version: its number and date in a column of their own, what changed beside them, a hairline between. */
.release { display: grid; grid-template-columns: 150px 1fr; gap: 0 32px; padding: 36px 0; border-top: 1px solid var(--faint) }
.release:first-of-type { margin-top: clamp(36px, 6vh, 56px) }
.when { position: sticky; top: 24px; align-self: start }
h2 { margin: 0; font-family: var(--display); font-weight: 600; font-size: 22px; letter-spacing: -0.02em }
h2 a { text-decoration: none }
h2 a:hover { color: var(--violet) }
time { display: block; margin-top: 4px; font-size: 13px; color: var(--soft) }
.what h3 { margin: 22px 0 8px; font-size: 13px; font-weight: 600; color: var(--soft) }
.what h3:first-child { margin-top: 3px }
.what ul { margin: 0; padding: 0; list-style: none }
.what li, .what p { font-size: 15px; line-height: 1.55; margin: 0 0 9px }
.what li { position: relative; padding-left: 18px }
.what li::before { content: ""; position: absolute; left: 2px; top: .62em; width: 5px; height: 5px; border-radius: 50%; background: var(--soft) }
/* What kind of change, in the knot's colours, so they mean something: new mint, improved violet, fixed coral. */
.what h3[data-kind="new"] { color: var(--mint) }
.what h3[data-kind="improved"] { color: var(--violet) }
.what h3[data-kind="fixed"] { color: var(--coral) }
.what h3[data-kind="new"] + ul li::before { background: var(--mint) }
.what h3[data-kind="improved"] + ul li::before { background: var(--violet) }
.what h3[data-kind="fixed"] + ul li::before { background: var(--coral) }
.what p:first-child { margin-top: 1px }
.what code { font: 13.5px ui-monospace, "SF Mono", Menlo, monospace; padding: 1px 5px; border-radius: 5px; background: rgba(255,255,255,.07) }
.what a { text-decoration: underline; text-underline-offset: 3px; text-decoration-color: rgba(244,244,247,.35) }

footer { max-width: 760px; margin: 0 auto; padding: 28px 28px 40px; border-top: 1px solid var(--faint); font-size: 13px; color: var(--soft) }
footer a { text-underline-offset: 3px; text-decoration-color: rgba(244,244,247,.3) }
footer a:hover { color: var(--ink) }

@media (max-width: 640px) {
  body { padding: 8px } .scene { border-radius: 16px; min-height: calc(100vh - 16px) }
  .top, main, footer { padding-left: 18px; padding-right: 18px }
  .release { grid-template-columns: 1fr; padding: 28px 0 }
  .when { position: static; display: flex; align-items: baseline; gap: 12px; margin-bottom: 14px }
  time { margin: 0 }
}
</style>
</head>
<body>
<div class="scene">
  <canvas id="sky" aria-hidden="true"></canvas>
  <svg width="0" height="0" style="position:absolute" aria-hidden="true"><defs>
    <mask id="underC" maskUnits="userSpaceOnUse" x="0" y="0" width="100" height="100"><rect width="100" height="100" fill="#fff"/><circle cx="59.5" cy="55.5" r="16" fill="none" stroke="#000" stroke-width="13.1"/></mask>
    <mask id="underA" maskUnits="userSpaceOnUse" x="0" y="0" width="100" height="100"><rect width="100" height="100" fill="#fff"/><circle cx="50" cy="39" r="16" fill="none" stroke="#000" stroke-width="13.1"/></mask>
    <mask id="underB" maskUnits="userSpaceOnUse" x="0" y="0" width="100" height="100"><rect width="100" height="100" fill="#fff"/><circle cx="40.5" cy="55.5" r="16" fill="none" stroke="#000" stroke-width="13.1"/></mask>
  </defs></svg>
  <header class="top">
    <a class="mark" href="/">
      <svg viewBox="19 16.25 62 62" aria-hidden="true"><g fill="none" stroke="#f4f4f6" stroke-width="7.5">
        <circle cx="50" cy="39" r="16" mask="url(#underC)"/><circle cx="40.5" cy="55.5" r="16" mask="url(#underA)"/><circle cx="59.5" cy="55.5" r="16" mask="url(#underB)"/>
      </g></svg>
      Bridge
    </a>
    <a class="get" href="/download">Download</a>
  </header>
  <main>
    <h1>What's new</h1>
    <p class="intro">Every version of Bridge, newest first. Bridge updates itself: when a new version is out, its panel offers Update.</p>
\(sections)
  </main>
  <footer>
    Also on <a href="https://github.com/OLIKAB/bridge/releases">GitHub</a>, with a <a href="https://github.com/OLIKAB/bridge/releases.atom">feed</a> to follow.
  </footer>
</div>
<script>
// The front page's aurora (website/index.html), a little quieter and lower. It drifts at half the speed of the
// scroll and fades out over 700 px; drawn at most 30 times a second, and not at all once it's out of sight.
(function () {
  const canvas = document.getElementById('sky');
  const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches;
  const gl = canvas.getContext('webgl', { antialias: false });
  if (!gl) { canvas.remove(); return; }
  const vs = 'attribute vec2 p;void main(){gl_Position=vec4(p,0.,1.);}';
  const fs = `precision highp float;
uniform vec2 r;uniform float t;
float h(vec2 p){return fract(sin(dot(p,vec2(127.1,311.7)))*43758.5453);}
float n(vec2 p){vec2 i=floor(p),f=fract(p);f=f*f*(3.-2.*f);
 return mix(mix(h(i),h(i+vec2(1,0)),f.x),mix(h(i+vec2(0,1)),h(i+vec2(1,1)),f.x),f.y);}
float fbm(vec2 p){float v=0.,a=.5;for(int i=0;i<5;i++){v+=a*n(p);p*=2.03;a*=.5;}return v;}
void main(){
 vec2 uv=gl_FragCoord.xy/r; float asp=r.x/r.y; vec2 q=vec2(uv.x*asp,uv.y);
 vec3 col=vec3(.02,.02,.031);
 for(int i=0;i<3;i++){
  float fi=float(i);
  float x=q.x*.7+fi*1.91;
  float base=.42+.1*fi+.08*sin(x*1.3+t*.05+fi*2.3)+.14*(fbm(vec2(x*.7,t*.02+fi))-.5);
  float d=uv.y-base;
  float edge=smoothstep(-.34,.04,d)*exp(-max(d,0.)*(2.6+fi*.5));
  float streak=pow(fbm(vec2(x*6.,t*.08+fi*3.)),2.3)*2.4;
  float a=edge*streak*(.5+.5*fbm(vec2(x*1.8,t*.04)));
  vec3 c=fi<1.?vec3(.30,.94,.71):fi<2.?vec3(.61,.55,1.):vec3(1.,.63,.44);
  col+=c*a*.3;
 }
 col+=(h(gl_FragCoord.xy+fract(t*7.)*91.)-.5)*.04;
 gl_FragColor=vec4(col,1.);}`;
  const sh = (type, src) => { const s = gl.createShader(type); gl.shaderSource(s, src); gl.compileShader(s); return s };
  const pr = gl.createProgram();
  gl.attachShader(pr, sh(gl.VERTEX_SHADER, vs)); gl.attachShader(pr, sh(gl.FRAGMENT_SHADER, fs)); gl.linkProgram(pr);
  if (!gl.getProgramParameter(pr, gl.LINK_STATUS)) { canvas.remove(); return; }
  gl.useProgram(pr);
  gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
  gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 1, -1, -1, 1, 1, 1]), gl.STATIC_DRAW);
  const loc = gl.getAttribLocation(pr, 'p'); gl.enableVertexAttribArray(loc); gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);
  const ur = gl.getUniformLocation(pr, 'r'), ut = gl.getUniformLocation(pr, 't');
  const size = () => { const d = Math.min(devicePixelRatio || 1, 1.5) * .7; canvas.width = canvas.clientWidth * d; canvas.height = canvas.clientHeight * d; gl.viewport(0, 0, canvas.width, canvas.height) };
  size(); addEventListener('resize', size);
  addEventListener('scroll', () => {
    canvas.style.transform = `translateY(${scrollY * .5}px)`;
    canvas.style.opacity = Math.max(0, 1 - scrollY / 700);
  }, { passive: true });
  const t0 = performance.now();
  let last = -Infinity;
  const frame = now => {
    if (!reduce) requestAnimationFrame(frame);
    if (now - last < 32 || scrollY > 800) return;
    last = now;
    gl.uniform2f(ur, canvas.width, canvas.height);
    gl.uniform1f(ut, reduce ? 30 : (now - t0) / 1000 + 30);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
  };
  requestAnimationFrame(frame);
})();
</script>
</body>
</html>

"""

try page.write(to: output, atomically: true, encoding: .utf8)
print("Wrote \(output.path) (\(releases.count) versions, latest \(releases[0].version)).")
