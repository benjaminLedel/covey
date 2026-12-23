// Builds the website mockup: every page of covey.work as a static HTML file
// in this folder, in the 2027 design.
//
//   node build.mjs <path to a checkout of the website repository>
//
// The texts are not retyped here. They come from the website's German
// catalogue (src/i18n/de.json), its route map (titles and descriptions), its
// blog posts and, for the documentation, from ../../docs of this repository.
// This file only decides how a page is laid out.
import { readFileSync, writeFileSync, readdirSync, existsSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const web = process.argv[2];
if (!web || !existsSync(join(web, 'src/i18n/de.json'))) {
  console.error('usage: node build.mjs <path to the website repository>');
  process.exit(1);
}
const cat = JSON.parse(readFileSync(join(web, 'src/i18n/de.json'), 'utf8'));
// Revised copy lies over the catalogue; see texte.de.json.
for (const [key, text] of Object.entries(JSON.parse(readFileSync(join(here, 'texte.de.json'), 'utf8')))) {
  if (key === '//') continue;
  const path = key.split('.'), last = path.pop();
  path.reduce((o, k) => (o[k] ??= {}), cat)[last] = text;
}
const { PAGES } = await import(pathToFileURL(join(web, 'src/lib/routes.mjs')).href);
const docsRoot = join(here, '../../docs');

const esc = s => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
const raw = key => {
  const v = key.split('.').reduce((o, k) => (o == null ? o : o[k]), cat);
  if (typeof v !== 'string') throw new Error('missing text: ' + key);
  return v;
};
const T = key => esc(raw(key));
const P = key => T('public.' + key);
const L = key => T('landing.' + key);
const meta = id => { const p = PAGES.find(p => p.id === id); return p ? { title: p.title.de, desc: p.description.de } : null; };

const GITHUB = 'https://github.com/benjaminLedel/covey';
const APP = '../app-clickdummy.html';
const LIVE = '../feld-animation.html';
const MARK = '<svg aria-hidden="true" viewBox="7 8 80 80" fill="currentColor"><circle cx="18.3" cy="64.6" r="6.66"/><circle cx="35.4" cy="45.7" r="7.94"/><circle cx="35.8" cy="72.5" r="5.49"/><circle cx="53.7" cy="38.7" r="7.13"/><circle cx="57.6" cy="58.5" r="5.32"/><circle cx="63.3" cy="24.8" r="6.74"/><circle cx="75.6" cy="65.9" r="7.88"/></svg>';

// A bird is drawn in the browser by ../flock.js; the page only says which one.
const bird = (name, state = 'working', cls = '') => `<span class="bird ${cls}" data-bird="${name}" data-state="${state}"></span>`;

const FIELDS = [
  { k: 'support', file: 'einsatz-support.html', bird: 'Ada', systems: ['Zendesk', 'Zammad', 'Salesforce Service Cloud', 'E-Mail (IMAP/SMTP)', 'Microsoft Teams'] },
  { k: 'entwicklung', file: 'einsatz-entwicklung.html', bird: 'Tomke', systems: ['GitLab', 'GitHub', 'Jira', 'Confluence', 'VulnDB'] },
  { k: 'qs', file: 'einsatz-qs.html', bird: 'Egon', systems: ['Browser (headless Chrome)', 'GitLab', 'GitHub', 'Jira'] },
  { k: 'mail', file: 'einsatz-mail.html', bird: 'Jonte', systems: ['E-Mail (IMAP/SMTP)', 'Nextcloud', 'SharePoint', 'Microsoft Teams'] },
  { k: 'seo', file: 'einsatz-seo.html', bird: 'Fenja', systems: ['Google Search Console', 'Browser (headless Chrome)', 'GitLab', 'GitHub'] },
];

/* ---------- navigation and frame ---------- */
const NAV = [
  ['produkt', [['plattform', 'plattform.html'], ['funktion', 'funktionen.html'], ['integrationen', 'integrationen.html'], ['companion', 'app.html']]],
  ['einsatz', FIELDS.map(f => [f.k, f.file])],
  ['entwickler', [['docs', 'docs.html'], ['quelltext', GITHUB], ['sdk', 'https://github.com/benjaminLedel/covey-plugin-sdk'], ['katalog', 'https://github.com/benjaminLedel/covey-plugins']]],
  ['unternehmen', [['blog', 'blog.html'], ['presse', 'presse.html'], ['kontakt', 'kontakt.html']]],
];
const ext = href => /^https?:/.test(href);
const entry = ([id, href]) => `<a href="${href}"${ext(href) ? ' rel="noopener"' : ''}><b>${P(`nav.eintrag.${id}.t`)}${ext(href) ? ' ↗' : ''}</b><span>${P(`nav.eintrag.${id}.d`)}</span></a>`;

function nav(group) {
  const menus = NAV.map(([g, items]) => `<details class="menu" name="nav"><summary class="tl"${g === group ? ' aria-current="true"' : ''}>${P('nav.gruppe.' + g)}</summary><div class="sheet">${items.map(entry).join('')}${g === 'einsatz' ? `<a class="all" href="einsatz.html">${P('einsatz.ctaAlle')} →</a>` : ''}</div></details>`).join('');
  const all = NAV.map(([g, items]) => `<div><h3>${P('nav.gruppe.' + g)}</h3>${items.map(([id, href]) => `<a href="${href}">${P(`nav.eintrag.${id}.t`)}</a>`).join('')}</div>`).join('');
  return `<a class="skip" href="#inhalt">${P('nav.sprung')}</a>
<header class="topbar" aria-label="${P('nav.aria')}">
  <a class="brand" href="index.html" aria-label="covey Startseite">${MARK} covey</a>
  <nav class="menus">${menus}</nav>
  <span class="grow"></span>
  <a class="tl wide" href="${GITHUB}" rel="noopener">GitHub ↗</a>
  <a class="tl wide" href="${APP}">${P('nav.login')}</a>
  <a class="btn sm primary" href="${APP}#mira">Demo öffnen</a>
  <button class="themebtn" type="button" data-theme-toggle aria-label="${T('theme.label')}" aria-pressed="false"></button>
  <details class="burger"><summary aria-label="${P('nav.menu')}"><i></i><i></i><i></i></summary><div class="drawer">${all}<div><h3>Demo</h3><a href="${APP}">App</a><a href="${LIVE}">Live-Ansicht</a><a href="registrieren.html">${P('signup.title')}</a></div></div></details>
</header>`;
}

function footer() {
  const col = (title, links) => `<div><h3>${title}</h3>${links.map(([t, h]) => `<a href="${h}">${t}</a>`).join('')}</div>`;
  return `<footer class="foot">
  <div class="roost" aria-hidden="true"><svg class="line" viewBox="0 0 1000 40" preserveAspectRatio="none"><path d="M-1 4 Q500 44 1001 4" fill="none" stroke="currentColor" stroke-width="2" vector-effect="non-scaling-stroke"/></svg>${['Jonte', 'Runa', 'Malte'].map((n, i) => bird(n, 'sleeping', 'r' + i)).join('')}</div>
  <div class="wrap cols">
    <div class="about"><a class="brand" href="index.html">${MARK} covey</a><p>${L('foot')}</p><p class="fine">Open Source · AGPL-3.0</p><p class="fine by">Ein Produkt von <a href="https://digitalworkhorse.de/" rel="noopener">Digital Workhorse</a></p></div>
    ${col(P('foot.produkt'), [[P('nav.eintrag.plattform.t'), 'plattform.html'], [P('nav.eintrag.funktion.t'), 'funktionen.html'], [P('nav.eintrag.integrationen.t'), 'integrationen.html'], [P('nav.eintrag.companion.t'), 'app.html'], [P('einsatz.ctaAlle'), 'einsatz.html']])}
    ${col(P('foot.ressourcen'), [[P('nav.eintrag.docs.t'), 'docs.html'], [P('nav.eintrag.blog.t'), 'blog.html'], [P('nav.eintrag.presse.t'), 'presse.html'], [P('nav.eintrag.kontakt.t'), 'kontakt.html'], ['GitHub ↗', GITHUB]])}
    ${col(P('foot.rechtliches'), [[P('nav.eintrag.impressum.t'), 'impressum.html'], [P('nav.eintrag.datenschutz.t'), 'datenschutz.html']])}
  </div>
</footer>`;
}

const written = [];
function page({ file, title, desc = '', group = '', body, cls = '' }) {
  const html = `<!doctype html>
<html lang="de">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${esc(title)}</title>
<meta name="description" content="${esc(desc)}">
<link rel="icon" href="../covey-mark-tile.svg">
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&display=swap">
<link rel="stylesheet" href="../flock.css">
<link rel="stylesheet" href="site.css">
<script src="../flock.js"></script>
<script src="site.js" defer></script>
</head>
<body class="${cls}">
${nav(group)}
<main id="inhalt">
${body}
</main>
${footer()}
</body>
</html>
`;
  writeFileSync(join(here, file), html);
  written.push(file);
}

/* ---------- building blocks ---------- */
const sky = `<div class="sky" aria-hidden="true"><svg viewBox="0 0 1440 550" preserveAspectRatio="xMidYMid slice"><defs><path id="cloud" d="M0 49C2 39 15 34 31 35C39 12 55 10 69 14C91-17 133-3 139 27C161 20 171 31 175 39C191 38 199 42 204 49Q114 55 0 49Z"/><path id="flying" d="M0 1q8-1 13 7 3-10 14-10" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></defs><g class="clouds"><use href="#cloud" transform="translate(-65 106) scale(1.63)"/><use href="#cloud" transform="translate(178 247) scale(.5)"/><use href="#cloud" transform="translate(1100 109) scale(.65)"/><use href="#cloud" transform="translate(1230 203) scale(1.35)"/></g><g class="far" opacity=".6"><use href="#flying" transform="translate(308 109) rotate(-13) scale(.8)"/><use href="#flying" transform="translate(347 91) rotate(6) scale(.46)"/><use href="#flying" transform="translate(1110 296) rotate(15) scale(.8)"/><use href="#flying" transform="translate(1147 319) rotate(-9) scale(.56)"/><use href="#flying" transform="translate(1082 326) rotate(4) scale(.44)"/></g></svg></div>`;

// The opening of every page but the first: a strip of sky, the title, and
// the bird that belongs to the page on its wire.
const hero = ({ eyebrow = '', title, lead = '', who = 'Mira', state = 'working', actions = '' }) => `<section class="phero">${sky}
  <div class="wrap">
    <div class="ptext">${eyebrow ? `<p class="eyebrow">${eyebrow}</p>` : ''}<h1>${title}</h1>${lead ? `<p class="lead">${lead}</p>` : ''}${actions ? `<div class="actions">${actions}</div>` : ''}</div>
    <div class="perch">${bird(who, state)}</div>
  </div>
  <svg class="pwire" viewBox="0 0 1000 30" preserveAspectRatio="none" aria-hidden="true"><path d="M-1 4 Q620 40 1001 10" fill="none" stroke="currentColor" stroke-width="2" vector-effect="non-scaling-stroke"/></svg>
</section>`;

const sec = (inner, { alt = false, id = '', cls = '' } = {}) => `<section class="sec${alt ? ' alt' : ''}${cls ? ' ' + cls : ''}"${id ? ` id="${id}"` : ''}><div class="wrap">${inner}</div></section>`;
const kopf = (title, lead = '', more = '') => `<div class="kopf"><h2>${title}</h2>${lead ? `<p>${lead}</p>` : ''}${more}</div>`;
const card = (t, d, extra = '') => `<article class="card">${extra}<h3>${t}</h3><p>${d}</p></article>`;
const cards = (items, cls = '') => `<div class="cards ${cls}">${items.join('')}</div>`;
const steps = items => `<ol class="steps">${items.map(([t, d]) => `<li><h3>${t}</h3><p>${d}</p></li>`).join('')}</ol>`;
const btn = (label, href, primary = false) => `<a class="btn${primary ? ' primary' : ''}" href="${href}">${label}</a>`;
const more = (label, href) => `<a class="more" href="${href}">${label}</a>`;
const cta = ({ title, lead, actions, who = 'Mira', state = 'waiting' }) => `<section class="sec"><div class="wrap"><div class="cta"><div>${bird(who, state)}</div><div><h2>${title}</h2><p>${lead}</p><div class="actions">${actions}</div></div></div></div></section>`;
const QUICKSTART = `git clone https://github.com/benjaminLedel/covey.git && cd covey
cp .env.example .env
echo "COVEY_MASTER_KEY=$(openssl rand -hex 32)" >> .env
make sandbox-images-pull
docker compose up -d --build`;
const code = text => `<div class="code"><button type="button" class="copy" data-copy>Kopieren</button><pre><code>${esc(text)}</code></pre></div>`;
const faq = items => `<div class="faq">${items.map(([q, a], i) => `<details${i ? '' : ' open'}><summary>${q}</summary><div class="ans">${a}</div></details>`).join('')}</div>`;
const ICON = {
  id: '<circle cx="12" cy="9" r="3.5"/><path d="M5 20c1-4 4-5.5 7-5.5s6 1.500 7 5.500"/>',
  box: '<path d="M4 8l8-4 8 4v8l-8 4-8-4z"/><path d="M4 8l8 4 8-4M12 12v8"/>',
  key: '<circle cx="8" cy="14" r="4"/><path d="M11 11l8-8M16 6l3 3"/>',
  shield: '<path d="M12 3l7 3v6c0 4-3 7-7 9-4-2-7-5-7-9V6z"/><path d="M9 12l2 2 4-4"/>',
  list: '<path d="M9 6h11M9 12h11M9 18h11"/><circle cx="4.500" cy="6" r="1"/><circle cx="4.500" cy="12" r="1"/><circle cx="4.500" cy="18" r="1"/>',
  eye: '<path d="M2 12s4-7 10-7 10 7 10 7-4 7-10 7S2 12 2 12z"/><circle cx="12" cy="12" r="3"/>',
};
const icon = k => `<svg class="ico" viewBox="0 0 24 24" aria-hidden="true">${ICON[k]}</svg>`;

/* ---------- a small Markdown reader for docs and blog ---------- */
function inline(s) {
  const keep = [];
  s = s.replace(/`([^`]+)`/g, (_, c) => { keep.push('<code>' + esc(c) + '</code>'); return '\u0000' + (keep.length - 1) + '\u0000'; });
  s = esc(s)
    .replace(/!\[([^\]]*)\]\(([^)]+)\)/g, '')
    .replace(/\[([^\]]+)\]\(([^)]+)\)/g, (_, t, h) => `<a href="${/^https?:/.test(h) ? h : '#'}">${t}</a>`)
    .replace(/&lt;(https?:[^&]+)&gt;/g, '<a href="$1">$1</a>')
    .replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>')
    .replace(/(^|[\s(])\*([^*\s][^*]*)\*/g, '$1<em>$2</em>')
    .replace(/(^|[\s(])_([^_\s][^_]*)_(?=[\s.,;:)]|$)/g, '$1<em>$2</em>');
  return s.replace(/\u0000(\d+)\u0000/g, (_, i) => keep[+i]);
}
function md(src) {
  const lines = src.replace(/\r/g, '').split('\n');
  let out = '', i = 0;
  const isBlock = l => /^(#{1,4} |```|> ?|\||\s*[-*] |\s*\d+\. )/.test(l);
  while (i < lines.length) {
    const l = lines[i];
    if (!l.trim()) { i++; continue; }
    if (l.startsWith('```')) { const buf = []; i++; while (i < lines.length && !lines[i].startsWith('```')) buf.push(lines[i++]); i++; out += code(buf.join('\n')); continue; }
    const h = l.match(/^(#{1,4}) (.*)$/);
    if (h) { out += `<h${h[1].length}>${inline(h[2])}</h${h[1].length}>`; i++; continue; }
    if (l.startsWith('>')) { const buf = []; while (i < lines.length && lines[i].startsWith('>')) buf.push(lines[i++].replace(/^> ?/, '')); out += `<blockquote>${md(buf.join('\n'))}</blockquote>`; continue; }
    if (l.startsWith('|')) {
      const rows = []; while (i < lines.length && lines[i].startsWith('|')) rows.push(lines[i++]);
      const cells = r => r.replace(/^\||\|\s*$/g, '').split(/(?<!\\)\|/).map(c => inline(c.trim().replace(/\\\|/g, '|')));
      const head = cells(rows[0]), body = rows.slice(/^\|[\s:|-]+$/.test(rows[1] || '') ? 2 : 1).map(cells);
      out += `<div class="tablewrap"><table>${head.some(c => c) ? `<thead><tr>${head.map(c => `<th>${c}</th>`).join('')}</tr></thead>` : ''}<tbody>${body.map(r => `<tr>${r.map(c => `<td>${c}</td>`).join('')}</tr>`).join('')}</tbody></table></div>`; continue;
    }
    const li = l.match(/^(\s*)([-*]|\d+\.) (.*)$/);
    if (li) {
      const ordered = /\d/.test(li[2]), base = li[1].length, items = [];
      while (i < lines.length) {
        const m = lines[i].match(/^(\s*)([-*]|\d+\.) (.*)$/);
        if (m && m[1].length === base) { items.push([m[3]]); i++; }
        else if (items.length && (lines[i].startsWith(' '.repeat(base + 2)) || (!lines[i].trim() && /^\s{2,}\S/.test(lines[i + 1] || '') && lines[i + 1].search(/\S/) > base))) { items[items.length - 1].push(lines[i].slice(Math.min(base + 2, lines[i].search(/\S|$/)))); i++; }
        else break;
      }
      const tag = ordered ? 'ol' : 'ul';
      out += `<${tag}>${items.map(it => { const rest = it.slice(1).join('\n'); return `<li>${inline(it[0])}${rest.trim() ? md(rest) : ''}</li>`; }).join('')}</${tag}>`; continue;
    }
    const buf = []; while (i < lines.length && lines[i].trim() && !(buf.length && isBlock(lines[i]))) buf.push(lines[i++].trim());
    out += `<p>${inline(buf.join(' '))}</p>`;
  }
  return out;
}
function front(text) {
  const m = text.match(/^---\n([\s\S]*?)\n---\n?/);
  const data = {}, faqs = [];
  if (m) {
    const unq = v => v.trim().replace(/^'(.*)'$/s, '$1').replace(/^"(.*)"$/s, '$1').replace(/''/g, "'");
    for (const line of m[1].split('\n')) {
      let x;
      if ((x = line.match(/^\s+- q: (.*)$/))) faqs.push([unq(x[1]), '']);
      else if ((x = line.match(/^\s+a: (.*)$/)) && faqs.length) faqs[faqs.length - 1][1] = unq(x[1]);
      else if ((x = line.match(/^([a-z]+): (.*)$/))) data[x[1]] = unq(x[2]);
    }
  }
  return { data, faqs, body: m ? text.slice(m[0].length) : text };
}

/* ---------- home ---------- */
{
  const m = meta('home');
  const features = [['id', 1], ['box', 2], ['key', 3], ['shield', 4], ['list', 5], ['eye', 6]].map(([ic, n]) => card(L(`f${n}t`), L(`f${n}d`), icon(ic)));
  const shots = [['team', 'agents'], ['organigramm', 'org'], ['aufgaben', 'backlog'], ['wissen', 'memory'], ['kosten', 'costs']];
  const posts = blogPosts().slice(0, 3);
  const body = `<section class="intro" id="start">${sky}
  <h1>Wer übernimmt das?</h1>
  <p>${L('pitch')}</p>
  <div class="actions"><a class="btn primary" href="${APP}#mira">Miras Anfrage prüfen</a><a class="meet" href="#team">Das Team kennenlernen</a></div>
  <div class="wire" role="group" aria-label="Ein Teammitglied auswählen"><svg class="line" viewBox="0 0 1000 100" preserveAspectRatio="none" aria-hidden="true"><path d="M-1 0 Q500 150 1001 0" fill="none" stroke="currentColor" stroke-width="2" vector-effect="non-scaling-stroke"/></svg></div>
</section>
<section id="team" class="wrap">
  <div class="conversation">
    <div class="speaker" id="role"></div>
    <div class="exchange" aria-live="polite">
      <p id="request"></p><p id="reply"></p>
      <div class="choices"><button type="button" class="btn primary" id="accept">Freigeben</button><button type="button" class="btn" id="decline">Ablehnen</button><button type="button" class="btn" id="again" hidden>Noch einmal</button></div>
      <small>Beispiel mit fiktiven Daten. Alle Aktionen sind simuliert.</small>
    </div>
  </div>
  <a href="${LIVE}" class="watch">Dem Team bei der Arbeit zusehen →</a>
</section>
${sec(`<div class="claim"><h2>${L('claim')}</h2><p>${L('was')}</p><ul>${[1, 2, 3].map(n => `<li>${L('point' + n)}</li>`).join('')}</ul></div>`)}
${sec(kopf(L('featuresTitle'), L('featuresLead')) + cards(features, 'three') + more(P('products.allFunctions'), 'funktionen.html'), { alt: true, id: 'funktionen' })}
${sec(kopf(P('shots.title'), P('shots.lead')) + `<div class="tabs" data-tabs><div class="tablist" role="tablist">${shots.map(([f, k], i) => `<button type="button" role="tab" aria-selected="${!i}">${P(`shots.${k}.t`)}</button>`).join('')}</div>${shots.map(([f, k], i) => `<figure role="tabpanel"${i ? ' hidden' : ''}><a href="${APP}" class="shot"><img src="shots/${f}.jpg" alt="${P(`shots.${k}.t`)}"${i ? ' loading="lazy"' : ''} width="1360" height="850"></a><figcaption>${P(`shots.${k}.d`)}</figcaption></figure>`).join('')}</div>`)}
${sec(kopf(L('howTitle')) + `<ol class="how">${[['Jonte', 'listening', 1], ['Ada', 'working', 2], ['Mira', 'waiting', 3]].map(([n, st, i]) => `<li>${bird(n, st)}<h3>${L(`s${i}t`)}</h3><p>${L(`s${i}d`)}</p></li>`).join('')}</ol>` + more(P('covey.seeFunctions'), 'plattform.html'), { alt: true })}
${sec(kopf(L('kreisTitel'), L('kreisLead')) + cards([1, 2, 3].map(n => card(L(`k${n}t`), L(`k${n}d`)))) + `<p class="after">${L('kreisSchluss')}</p>`)}
${sec(kopf(L('stellenTitel'), L('stellenLead')) + `<div class="tabs jobs" data-tabs><div class="tablist" role="tablist">${FIELDS.map((f, i) => `<button type="button" role="tab" aria-selected="${!i}">${P(`einsatz.${f.k}.title`)}</button>`).join('')}</div>${FIELDS.map((f, i) => `<div class="job" role="tabpanel"${i ? ' hidden' : ''}>${bird(f.bird, 'working')}<div><h3>${P(`einsatz.${f.k}.title`)}</h3><p>${P(`einsatz.${f.k}.lead`)}</p><dl><div><dt>${L('stellenWeckt')}</dt><dd>${P(`einsatz.${f.k}.s1t`)}</dd></div><div><dt>${L('stellenGrenze')}</dt><dd>${P(`einsatz.${f.k}.g1t`)}</dd></div></dl>${more(P('einsatz.mehr'), f.file)}</div></div>`).join('')}</div>` + more(P('einsatz.ctaAlle'), 'einsatz.html'), { alt: true, id: 'einsatz' })}
${sec(`<div class="statement">${bird('Malte', 'thinking')}<div><h2>${L('keinTitel')}</h2><p>${L('keinText')}</p></div></div>`)}
${sec(kopf(L('wegeTitel'), L('wegeLead')) + `<div class="ways"><article class="card way"><h3>${L('weg1Titel')}</h3><p>${L('weg1Text')}</p>${code(QUICKSTART)}${btn(L('weg1Cta'), 'docs-quickstart.html', true)}</article><article class="card way">${bird('Runa', 'sleeping')}<h3>${L('weg2Titel')}</h3><p>${L('weg2Text')}</p>${btn(L('weg2Cta'), 'registrieren.html')}</article></div>`, { alt: true, id: 'betrieb' })}
${sec(`<div class="split">${kopf(L('faqTitel'), L('faqLead'), more(P('nav.eintrag.docs.t'), 'docs.html'))}${faq([1, 2, 3, 4, 5, 6, 7].map(n => [L(`faq${n}f`), `<p>${L(`faq${n}a`)}</p>`]))}</div>`, { id: 'fragen' })}
${posts.length ? sec(kopf(L('neu')) + `<div class="posts">${posts.map(postRow).join('')}</div>` + more(P('nav.eintrag.blog.t'), 'blog.html'), { alt: true }) : ''}`;
  page({ file: 'index.html', title: m.title, desc: m.desc, body, cls: 'home' });
}

/* ---------- product ---------- */
{
  const GROUPS = [
    ['structure', 'Mira', ['orgchart', 'hiring', 'profiles', 'identity']],
    ['work', 'Ada', ['backlog', 'targets', 'gitlab', 'email', 'skills', 'runtimes', 'app']],
    ['platform', 'Malte', ['sandbox', 'workplaces', 'runner']],
    ['control', 'Egon', ['secrets', 'guardrails', 'egress', 'observability', 'costs', 'indicators', 'killswitch', 'files']],
    ['memory', 'Tomke', ['wiki', 'dream']],
    ['improvement', 'Fenja', ['doctor', 'inbox', 'toolrequest', 'workrecord']],
  ];
  const m = meta('funktion');
  page({
    file: 'funktionen.html', title: m.title, desc: m.desc, group: 'produkt',
    body: hero({ eyebrow: P('function.eyebrow'), title: P('function.title'), lead: P('function.lead'), who: 'Ada' }) +
      `<nav class="jump wrap" aria-label="Gruppen">${GROUPS.map(([g]) => `<a href="#${g}">${P('function.groups.' + g)}</a>`).join('')}</nav>` +
      GROUPS.map(([g, who, items], i) => sec(`<div class="group"><div class="ghead">${bird(who, 'working')}<h2>${P('function.groups.' + g)}</h2><p class="glead">${T('neu.group.' + g)}</p><p class="count">${items.length} Fähigkeiten</p>${more(P('function.groupDocs'), 'docs.html')}</div>${cards(items.map(k => card(P(`function.cap.${k}.t`), P(`function.cap.${k}.d`))), 'two')}</div>`, { alt: i % 2 === 1, id: g })).join('') +
      cta({ title: P('function.ctaTitle'), lead: P('function.ctaLead'), actions: btn(L('weg1Cta'), 'docs-quickstart.html', true) + btn(P('function.ctaCovey'), 'plattform.html'), who: 'Malte', state: 'working' }),
  });
}
{
  const ENG = [['claude-code', 'ready'], ['codex', 'planned'], ['educa-ai', 'ready'], ['own', 'seam']];
  const SYS = [
    ['work', [['zammad', 'webhook'], ['salesforce', 'poll'], ['zendesk', 'poll'], ['github', 'webhook'], ['gitlab', 'poll'], ['jira', 'webhook'], ['email', 'poll'], ['teams', 'webhook'], ['searchconsole', 'readonly']]],
    ['files', [['confluence', 'ondemand'], ['nextcloud', 'poll'], ['sharepoint', 'poll']]],
    ['sandbox', [['browser', 'nosecret'], ['dev', 'nosecret'], ['vulndb', 'nosecret'], ['k8s', 'readonly']]],
  ];
  const TINT = ['Mira', 'Ada', 'Egon', 'Tomke', 'Runa', 'Jonte', 'Fenja', 'Malte'];
  let n = 0;
  const tile = (name, tag, d) => `<article class="card sys"><span class="mono-tile" data-tint="${TINT[n++ % TINT.length]}">${esc(raw(name).replace(/[^A-Za-zÄÖÜ]/g, '').slice(0, 1))}</span><h3>${esc(raw(name))}</h3><span class="tag">${tag}</span><p>${d}</p></article>`;
  const m = meta('integrationen');
  page({
    file: 'integrationen.html', title: m.title, desc: m.desc, group: 'produkt',
    body: hero({ eyebrow: P('integrations.eyebrow'), title: P('integrations.title'), lead: P('integrations.lead'), who: 'Egon' }) +
      `<nav class="jump wrap" aria-label="Gruppen"><span class="sum">${T('neu.int.count')}</span>${[['engines', 'integrations.groups.engines'], ...SYS.map(([g]) => [g, 'integrations.groups.' + g])].map(([id, k]) => `<a href="#${id}">${P(k)}</a>`).join('')}</nav>` +
      sec(kopf(P('integrations.groups.engines'), P('integrations.enginesLead')) + cards(ENG.map(([k, tag]) => tile(`public.integrations.eng.${k}.t`, P('integrations.engineTag.' + tag), P(`integrations.eng.${k}.d`))), 'two'), { id: 'engines' }) +
      SYS.map(([g, items], i) => sec(kopf(P('integrations.groups.' + g)) + cards(items.map(([k, tag]) => tile(`public.integrations.sys.${k}.t`, P('integrations.tag.' + tag), P(`integrations.sys.${k}.d`))), 'three'), { alt: i % 2 === 0, id: g })).join('') +
      sec(kopf(P('integrations.groups.extend'), P('integrations.extendLead')) + cards(['manifest', 'mcp'].map(k => card(P(`integrations.ext.${k}.t`), P(`integrations.ext.${k}.d`))), 'two'), { alt: true }) +
      sec(`<div class="statement">${bird('Egon', 'listening')}<div><h2>${P('integrations.brokerTitle')}</h2><p>${P('integrations.brokerLead')}</p></div></div>`) +
      cta({ title: P('integrations.ctaTitle'), lead: P('integrations.ctaLead'), actions: btn(P('products.allFunctions'), 'funktionen.html', true) + btn(P('function.ctaCovey'), 'plattform.html'), who: 'Ada', state: 'working' }),
  });
}
{
  const m = meta('produkt-covey');
  page({
    file: 'plattform.html', title: m.title, desc: m.desc, group: 'produkt',
    body: hero({ eyebrow: P('covey.eyebrow'), title: L('claim'), lead: P('covey.lead'), who: 'Mira', state: 'waiting', actions: btn(P('covey.seeFunctions'), 'funktionen.html', true) + btn(L('weg1Cta'), 'docs-quickstart.html') }) +
      sec(kopf(P('covey.pillarsTitle')) + cards(['identity', 'sandbox', 'broker', 'control', 'delivery'].map(k => card(P(`covey.pillars.${k}.t`), P(`covey.pillars.${k}.d`))), 'three')) +
      sec(`<div class="split">${kopf(P('covey.whoTitle'), P('covey.whoLead'))}<ul class="who">${[['Malte', 'admin'], ['Mira', 'lead'], ['Egon', 'security'], ['Tomke', 'audit'], ['Fenja', 'finance']].map(([b, k]) => `<li>${bird(b, 'working')}<span><b>${T(`neu.who.${k}.t`)}</b> ${T(`neu.who.${k}.d`)}</span></li>`).join('')}</ul></div>`, { alt: true }) +
      sec(kopf(P('covey.archTitle'), P('covey.archLead')) + cards(['control', 'data', 'daemon', 'runner', 'postgres', 'swap'].map(k => card(P(`covey.arch.${k}.t`), P(`covey.arch.${k}.d`))), 'three') + more(P('covey.archDocs'), 'docs-architecture.html')) +
      cta({ title: P('covey.ctaTitle'), lead: P('covey.ctaLead'), actions: btn('Demo öffnen', APP + '#mira', true) + btn(L('weg1Cta'), 'docs-quickstart.html') }),
  });
}
{
  // The app for phone and desktop. The facts are those of docs/de/operations/apps.md.
  const A = k => T('neu.app.' + k), yes = '<span class="yes">ja</span>', no = '<span class="no">–</span>';
  const rows = [
    ['Koppeln', 'QR-Code', 'QR-Code', 'Link', 'Link'],
    ['Mitteilungen', 'Push', 'Push', 'solange die App läuft', no],
    ['Freigaben und Vorschläge entscheiden', yes, yes, yes, yes],
    ['Diktat in der App', yes, yes, yes, yes],
    ['Überall diktieren', no, no, yes, no],
    ['Einen Agenten anrufen (Test)', no, no, yes, no],
    ['Eine Audiodatei transkribieren', yes, yes, yes, no],
    ['Sich selbst aktualisieren', 'TestFlight, für Tester', no, yes, no],
  ];
  page({
    file: 'app.html', title: 'covey-App — für iPhone, Android, Mac und Windows', desc: raw('neu.app.lead'), group: 'produkt',
    body: hero({ eyebrow: A('eyebrow'), title: A('title'), lead: A('lead'), who: 'Mira', state: 'waiting', actions: btn('App-Vorschau öffnen', APP, true) + btn(P('nav.eintrag.docs.t'), 'docs-apps.html') + `<span class="note">${A('status')}</span>` }) +
      sec(kopf(A('doTitle')) + cards(['decide', 'write', 'notify', 'call'].map(k => card(A(`do.${k}.t`), A(`do.${k}.d`))), 'two')) +
      sec(kopf(A('pairTitle'), A('pairLead')) + steps([1, 2, 3].map(n => [A(`pair.${n}.t`), A(`pair.${n}.d`)])), { alt: true }) +
      sec(kopf(A('whereTitle'), A('whereLead')) + `<div class="prose matrix"><div class="tablewrap"><table><thead><tr><th></th><th>iPhone / iPad</th><th>Android</th><th>Mac</th><th>Windows</th></tr></thead><tbody>${rows.map(r => `<tr>${r.map((c, i) => i ? `<td>${c}</td>` : `<th scope="row">${c}</th>`).join('')}</tr>`).join('')}</tbody></table></div></div>`) +
      sec(kopf(A('getTitle')) + cards(['ios', 'android', 'mac', 'win'].map(k => card(A(`get.${k}.t`), A(`get.${k}.d`))), 'two'), { alt: true }) +
      cta({ title: A('ctaTitle'), lead: A('ctaLead'), actions: btn('App-Vorschau öffnen', APP, true) + btn(P('nav.eintrag.docs.t'), 'docs-apps.html') }),
  });
}

/* ---------- fields of work ---------- */
{
  const m = meta('einsatz');
  page({
    file: 'einsatz.html', title: m.title, desc: m.desc, group: 'einsatz',
    body: hero({ title: P('einsatz.titel'), lead: P('einsatz.lead'), who: 'Ada' }) +
      sec(`<div class="fields">${FIELDS.map(f => `<a class="card field" href="${f.file}">${bird(f.bird, 'working')}<h3>${P(`einsatz.${f.k}.title`)}</h3><p>${P(`nav.eintrag.${f.k}.d`)}</p><span class="more">${P('einsatz.mehr')}</span></a>`).join('')}</div>`) +
      sec(`<div class="statement">${bird('Fenja', 'thinking')}<div><h2>${P('einsatz.warumTitel')}</h2><p>${P('einsatz.warumText')}</p></div></div>`, { alt: true }) +
      cta({ title: P('einsatz.ctaTitel'), lead: P('einsatz.ctaLead'), actions: btn(L('weg1Cta'), 'docs-quickstart.html', true) + btn(P('einsatz.ctaDocs'), 'docs.html'), who: 'Malte', state: 'working' }),
  });
  for (const f of FIELDS) {
    const e = k => P(`einsatz.${f.k}.${k}`), mm = meta('einsatz-' + f.k);
    page({
      file: f.file, title: mm.title, desc: mm.desc, group: 'einsatz',
      body: hero({ eyebrow: P('nav.gruppe.einsatz'), title: e('title'), lead: e('lead'), who: f.bird }) +
        sec(`<div class="statement plain"><div><h2>${e('lageTitel')}</h2><p>${e('lageText')}</p></div></div>`) +
        sec(kopf(e('ablaufTitel'), e('ablaufLead')) + steps([1, 2, 3, 4].map(n => [e(`s${n}t`), e(`s${n}d`)])), { alt: true }) +
        sec(kopf(P('einsatz.systemeTitel'), P('einsatz.systemeLead')) + `<ul class="chips">${f.systems.map(s => `<li>${esc(s)}</li>`).join('')}</ul>` + more(P('einsatz.systemeMehr'), 'integrationen.html')) +
        sec(kopf(P('einsatz.grenzenTitel'), e('grenzenLead')) + cards([1, 2, 3].map(n => card(e(`g${n}t`), e(`g${n}d`), icon(['shield', 'key', 'eye'][n - 1]))), 'three'), { alt: true }) +
        cta({ title: P('einsatz.ctaTitel'), lead: P('einsatz.ctaLead'), actions: btn(L('weg1Cta'), 'docs-quickstart.html', true) + btn(P('einsatz.ctaAlle'), 'einsatz.html'), who: f.bird }),
    });
  }
}

/* ---------- company ---------- */
{
  const m = meta('presse');
  const marks = [['wortmarke', 'word'], ['signet', 'sign'], ['wortmarkeHell', 'word dark'], ['signetHell', 'sign dark'], ['kachel', 'tile']];
  page({
    file: 'presse.html', title: m.title, desc: m.desc, group: 'unternehmen',
    body: hero({ title: P('presse.titel'), lead: P('presse.lead'), who: 'Jonte', state: 'listening', actions: `<span class="btn primary" aria-disabled="true">${P('presse.kitCta')}</span><span class="note">${P('presse.kitHinweis')}</span>` }) +
      sec(kopf(P('presse.textTitel'), P('presse.textLead')) + `<div class="quotes"><article class="card"><h3>${P('presse.kurzTitel')}</h3><p>${P('presse.kurz')}</p></article><article class="card"><h3>${P('presse.langTitel')}</h3><p>${P('presse.lang1')}</p><p>${P('presse.lang2')}</p></article></div>`) +
      sec(`<div class="split">${kopf(P('presse.eckdatenTitel'))}<ul class="facts">${[1, 2, 3, 4, 5].map(n => `<li>${P('presse.eckdaten' + n)}</li>`).join('')}</ul></div>`, { alt: true }) +
      sec(kopf(P('presse.markeTitel'), P('presse.markeLead')) + `<div class="marks">${marks.map(([k, c]) => `<figure><div class="plate ${c}">${c.startsWith('tile') ? '<img src="../covey-mark-tile.svg" alt="">' : MARK + (c.startsWith('word') ? '<b>covey</b>' : '')}</div><figcaption>${P('presse.marke.' + k)}</figcaption></figure>`).join('')}</div>`) +
      sec(kopf(P('presse.bilderTitel'), P('presse.bilderLead')) + `<div class="gallery">${['team', 'gespraech', 'aufgaben', 'wissen', 'kosten', 'organigramm'].map(f => `<a href="shots/${f}.jpg"><img src="shots/${f}.jpg" alt="" loading="lazy" width="1360" height="850"></a>`).join('')}</div>`, { alt: true }) +
      cta({ title: P('presse.ctaTitel'), lead: P('presse.ctaLead'), actions: btn(P('kontakt.titel'), 'kontakt.html', true), who: 'Jonte' }),
  });
}
{
  const m = meta('kontakt');
  const way = (k, href, who) => `<a class="card field" href="${href}">${bird(who, 'listening')}<h3>${P(`kontakt.${k}.t`)}</h3><p>${P(`kontakt.${k}.d`)}</p><span class="more">${P(`kontakt.${k}.a`)}</span></a>`;
  page({
    file: 'kontakt.html', title: m.title, desc: m.desc, group: 'unternehmen',
    body: hero({ title: P('kontakt.titel'), lead: P('kontakt.lead'), who: 'Jonte', state: 'listening' }) +
      sec(`<div class="fields three">${way('mail', 'mailto:' + raw('public.kontakt.mail.a'), 'Jonte')}${way('warteliste', 'registrieren.html', 'Runa')}${way('issues', GITHUB + '/issues', 'Egon')}</div>`) +
      sec(`<div class="statement plain"><div><h2>${P('kontakt.anschriftTitel')}</h2><p>${P('kontakt.anschriftText')}</p>${more(P('nav.eintrag.impressum.t'), 'impressum.html')}</div></div>`, { alt: true }),
  });
}
{
  const m = meta('registrieren');
  page({
    file: 'registrieren.html', title: m.title, desc: m.desc,
    body: hero({ eyebrow: P('signup.eyebrow'), title: P('signup.title'), lead: P('signup.lead'), who: 'Runa', state: 'listening' }) +
      sec(`<div class="split signup"><form class="card form" onsubmit="return false"><label>Wartelisten-Code<input type="text" placeholder="XXXX-XXXX" autocomplete="off"></label><label>E-Mail<input type="email" placeholder="name@example.org" autocomplete="off"></label><button class="btn primary" type="submit">${P('signup.cta')}</button><p class="fine">Entwurf: Dieses Formular sendet nichts.</p></form><div>${kopf(P('signup.howTitle'))}${steps(['code', 'org', 'start'].map(k => [P(`signup.steps.${k}.t`), P(`signup.steps.${k}.d`)]))}</div></div>`) +
      sec(`<div class="split">${kopf(P('signup.selfTitle'), P('signup.selfLead'), `<ul class="facts">${[1, 2, 3].map(n => `<li>${P('signup.self' + n)}</li>`).join('')}</ul>` + more(P('signup.toDocs'), 'docs-quickstart.html'))}${code(QUICKSTART)}</div>`, { alt: true }) +
      cta({ title: P('signup.ctaTitle'), lead: P('signup.ctaLead'), actions: btn(P('signup.cta'), '#inhalt', true) + btn(L('weg1Cta'), 'docs-quickstart.html'), who: 'Runa', state: 'waiting' }),
  });
}
for (const id of ['impressum', 'datenschutz']) {
  // The legal texts name people and addresses; they stay in the website
  // repository and are not copied into this one.
  const m = meta(id);
  page({
    file: id + '.html', title: m.title, desc: m.desc,
    body: hero({ title: P(`nav.eintrag.${id}.t`), lead: P(`nav.eintrag.${id}.d`), who: 'Malte', state: 'sleeping' }) +
      sec(`<div class="prose"><p>Dieser Entwurf zeigt nur die Gestaltung der Seite. Der rechtliche Text wird unverändert aus der bestehenden Website übernommen.</p><h2>Überschrift eines Abschnitts</h2><p>Absätze stehen in einer einzigen, gut lesbaren Spalte. Zwischenüberschriften gliedern den Text; Hervorhebungen gibt es nur dort, wo das Gesetz eine Angabe verlangt.</p><h3>Unterabschnitt</h3><ul><li>Angabe eins</li><li>Angabe zwei</li><li>Angabe drei</li></ul><p>Ein Verweis führt zu ${id === 'impressum' ? '<a href="datenschutz.html">Datenschutz</a>' : '<a href="impressum.html">Impressum</a>'} und zu <a href="kontakt.html">Kontakt</a>.</p></div>`),
  });
}
page({
  file: '404.html', title: raw('public.notFound.title') + ' — covey', cls: 'lost',
  body: `<section class="intro lostpage">${sky}<div class="lostbird">${bird('Runa', 'sleeping')}</div><h1>${P('notFound.title')}</h1><p>${P('notFound.text')}</p><div class="actions">${btn(P('notFound.home'), 'index.html', true)}${btn(P('nav.eintrag.docs.t'), 'docs.html')}</div></section>`,
});

/* ---------- blog ---------- */
function blogPosts() {
  const dir = join(web, 'src/inhalte/blog/de');
  if (!existsSync(dir)) return [];
  return readdirSync(dir).filter(f => f.endsWith('.md')).map(f => {
    const { data, body } = front(readFileSync(join(dir, f), 'utf8'));
    return { slug: data.slug || f.replace(/\.md$/, ''), title: data.titel || '', desc: data.beschreibung || '', date: data.datum || '', tags: (data.schlagworte || '').replace(/[\[\]]/g, '').split(',').map(s => s.trim()).filter(Boolean), body };
  }).sort((a, b) => b.date.localeCompare(a.date));
}
function day(d) { const [y, m, dd] = d.split('-'); return y ? `${+dd}. ${['Januar', 'Februar', 'März', 'April', 'Mai', 'Juni', 'Juli', 'August', 'September', 'Oktober', 'November', 'Dezember'][+m - 1]} ${y}` : ''; }
function postRow(p) { return `<a class="post" href="blog-${p.slug}.html"><time datetime="${p.date}">${day(p.date)}</time><h3>${esc(p.title)}</h3><p>${esc(p.desc)}</p><span class="tags">${p.tags.map(esc).join(' · ')}</span></a>`; }
{
  const posts = blogPosts();
  page({
    file: 'blog.html', title: raw('public.blog.title') + ' — covey', desc: raw('public.blog.lead'), group: 'unternehmen',
    body: hero({ eyebrow: P('blog.eyebrow'), title: P('blog.title'), lead: P('blog.lead'), who: 'Fenja', state: 'thinking' }) +
      sec(posts.length ? `<div class="posts">${posts.map(postRow).join('')}</div>` : `<p>${P('blog.leer')}</p>`),
  });
  for (const p of posts) page({
    file: `blog-${p.slug}.html`, title: p.title + ' — covey', desc: p.desc, group: 'unternehmen', cls: 'reading',
    body: `<article class="wrap article"><a class="back" href="blog.html">← ${P('blog.zurueck')}</a><p class="eyebrow"><time datetime="${p.date}">${day(p.date)}</time>${p.tags.length ? ' · ' + p.tags.map(esc).join(' · ') : ''}</p><h1>${esc(p.title)}</h1><p class="lead">${esc(p.desc)}</p><div class="prose">${md(p.body)}</div></article>`,
  });
}

/* ---------- documentation ---------- */
{
  const yml = readFileSync(join(docsRoot, 'sections.yml'), 'utf8').split('\n').filter(l => !l.trim().startsWith('#'));
  const sections = [];
  for (const l of yml) {
    let x;
    if ((x = l.match(/^\s+- id: (\S+)/))) sections.push({ id: x[1], title: x[1], pages: [] });
    else if ((x = l.match(/title: \{ de: ([^,]+),/))) sections[sections.length - 1].title = x[1].trim();
    else if ((x = l.match(/^\s+- ([a-z0-9-]+)\s*$/)) && sections.length) sections[sections.length - 1].pages.push(x[1]);
  }
  const docs = [];
  for (const s of sections) for (const p of s.pages) {
    const de = join(docsRoot, 'de', s.id, p + '.md'), en = join(docsRoot, 'en', s.id, p + '.md');
    const file = existsSync(de) ? de : existsSync(en) ? en : null;
    if (!file) continue;
    const f = front(readFileSync(file, 'utf8'));
    docs.push({ sec: s, id: p, english: file === en, title: f.data.title || p, desc: f.data.description || '', faqs: f.faqs, body: f.body.replace(/^\s*# .*\n/, '') });
  }
  const side = cur => `<nav class="docnav" aria-label="${P('docs.aria')}"><details class="docmenu" open><summary>${P('docs.title')}</summary>${sections.map(s => { const ps = docs.filter(d => d.sec === s); return ps.length ? `<h3>${esc(s.title)}</h3>${ps.map(d => `<a href="docs-${d.id}.html"${d === cur ? ' aria-current="page"' : ''}>${esc(d.title)}</a>`).join('')}` : ''; }).join('')}</details></nav>`;
  docs.forEach((d, i) => {
    const prev = docs[i - 1], next = docs[i + 1];
    page({
      file: `docs-${d.id}.html`, title: d.title + ' — covey ' + raw('public.docs.title'), desc: d.desc, group: 'entwickler', cls: 'reading',
      body: `<div class="wrap docs">${side(d)}<article><p class="eyebrow">${esc(d.sec.title)}</p><h1>${esc(d.title)}</h1>${d.english ? `<p class="notice">${P('docs.onlyEnglish')}</p>` : ''}<div class="prose">${md(d.body)}</div>${d.faqs.length ? `<h2 class="faqh">${P('docs.faq')}</h2>${faq(d.faqs.map(([q, a]) => [inline(q), `<p>${inline(a)}</p>`]))}` : ''}<nav class="pager" aria-label="${P('docs.pagerAria')}">${prev ? `<a href="docs-${prev.id}.html"><small>← ${P('docs.prev')}</small>${esc(prev.title)}</a>` : '<span></span>'}${next ? `<a class="next" href="docs-${next.id}.html"><small>${P('docs.next')} →</small>${esc(next.title)}</a>` : ''}</nav></article></div>`,
    });
  });
  // The entry to the documentation: the sections as a table of contents.
  page({
    file: 'docs.html', title: raw('public.docs.title') + ' — covey', desc: raw('public.nav.eintrag.docs.d'), group: 'entwickler',
    body: hero({ eyebrow: P('nav.gruppe.entwickler'), title: P('docs.title'), lead: P('nav.eintrag.docs.d'), who: 'Tomke', state: 'working', actions: btn(L('weg1Cta'), 'docs-quickstart.html', true) + btn(P('nav.eintrag.quelltext.t') + ' ↗', GITHUB) }) +
      sec(`<div class="toc">${sections.map(s => { const ps = docs.filter(d => d.sec === s); return ps.length ? `<section class="card"><h2>${esc(s.title)}</h2>${ps.map(d => `<a href="docs-${d.id}.html"><b>${esc(d.title)}</b><span>${esc(d.desc)}</span></a>`).join('')}</section>` : ''; }).join('')}</div>`),
  });
}

console.log(written.length + ' pages written to ' + here);
