// Behaviour shared by every page of the website mockup. The pages themselves
// are written by build.mjs; the birds are drawn by ../flock.js.
(() => {
  const all = (sel, root = document) => [...root.querySelectorAll(sel)];

  all('[data-bird]').forEach(el => { el.innerHTML = coveyBird(el.dataset.bird, el.dataset.state); });
  all('[data-tint]').forEach(el => el.style.setProperty('--tint', coveyBird.tint(el.dataset.tint)));

  // Menus: one open at a time (the name attribute does that), closed by a
  // click elsewhere or by Escape.
  const menus = all('.topbar details');
  document.addEventListener('click', e => menus.forEach(m => { if (!m.contains(e.target)) m.open = false; }));
  document.addEventListener('keydown', e => { if (e.key === 'Escape') menus.forEach(m => { if (m.open) { m.open = false; m.querySelector('summary').focus(); } }); });

  // Tabs: a row of buttons, one panel each, arrow keys move along the row.
  all('[data-tabs]').forEach(box => {
    const tabs = all('[role=tab]', box), panels = all('[role=tabpanel]', box);
    const pick = i => { tabs.forEach((t, j) => { t.setAttribute('aria-selected', String(i === j)); t.tabIndex = i === j ? 0 : -1; }); panels.forEach((p, j) => { p.hidden = i !== j; }); };
    tabs.forEach((t, i) => {
      t.addEventListener('click', () => pick(i));
      t.addEventListener('keydown', e => { const d = e.key === 'ArrowRight' ? 1 : e.key === 'ArrowLeft' ? -1 : 0; if (d) { const n = (i + d + tabs.length) % tabs.length; pick(n); tabs[n].focus(); } });
    });
    pick(0);
  });

  all('[data-copy]').forEach(b => b.addEventListener('click', () => {
    const text = b.parentElement.querySelector('code').textContent;
    (navigator.clipboard ? navigator.clipboard.writeText(text) : Promise.reject()).then(() => { b.textContent = 'Kopiert'; setTimeout(() => { b.textContent = 'Kopieren'; }, 1600); }, () => {});
  }));

  // Sections rise into place once, when they are first scrolled to.
  if ('IntersectionObserver' in window && matchMedia('(prefers-reduced-motion:no-preference)').matches) {
    const seen = new IntersectionObserver(es => es.forEach(e => { if (e.isIntersecting) { e.target.classList.add('in'); seen.unobserve(e.target); } }), { rootMargin: '0px 0px -8% 0px' });
    all('.sec > .wrap > *').forEach(el => { el.classList.add('rise'); seen.observe(el); });
  }

  // Home: the flock on its wire, and one request to decide.
  const wire = document.querySelector('.wire');
  if (!wire) return;
  const team = [
    { name: 'Jonte', job: 'Posteingang', state: 'sleeping', size: .77,
      request: 'Welche Mails brauchen heute eine Antwort?',
      reply: 'Ich habe drei markiert. Für die Terminanfrage ist noch ein Platz am Freitag frei. Soll ich 11 Uhr vorschlagen?',
      done: 'Ich habe den Freitag um 11 Uhr vorgeschlagen.' },
    { name: 'Ada', job: 'Kundendienst', state: 'working', size: .91,
      request: 'Schau bitte nach, was mit der letzten Lieferung passiert ist.',
      reply: 'Das Paket kam zwei Tage zu spät. Laut unserer Liefergarantie können wir 40 € erstatten. Soll ich die Gutschrift senden?',
      done: 'Die Gutschrift über 40 € ist unterwegs. Ich habe sie im Vorgang vermerkt.' },
    { name: 'Mira', job: 'Recherche', state: 'waiting', size: 1.15,
      request: 'Wer kann für uns 100 Pakete im Monat verschicken?',
      reply: 'Ich habe drei passende Anbieter gefunden. Darf ich bei Versand Nord, Paketwerk und Stadtpost nach einem Angebot fragen?',
      done: 'Alle drei Anfragen sind raus. Sobald die Angebote da sind, vergleiche ich sie für dich.' },
    { name: 'Egon', job: 'Qualitätssicherung', state: 'working', size: .93,
      request: 'Warum fehlen im Export die Umlaute?',
      reply: 'Die Datei war falsch kodiert. Ich habe das korrigiert und alle sechs Tests sind grün. Soll ich die Änderung zur Prüfung einreichen?',
      done: 'Der Merge Request steht zur Prüfung bereit.' },
    { name: 'Tomke', job: 'Entwicklung', state: 'thinking', size: .8,
      request: 'Betrifft der Fehler noch andere Exporte?',
      reply: 'Beim Kundenexport fehlen die Umlaute ebenfalls. Ich habe einen Test geschrieben. Soll ich ein Ticket für die Entwicklung anlegen?',
      done: 'Das Ticket ist angelegt. Den Test habe ich direkt angehängt.' }
  ];
  const byId = id => document.getElementById(id);
  let current;
  const birds = team.map((person, i) => {
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'perched';
    button.setAttribute('aria-controls', 'team');
    button.style.setProperty('--size', person.size);
    button.innerHTML = coveyBird(person.name, person.state) + '<span>' + person.name + '</span>';
    button.onclick = () => { select(i); byId('team').scrollIntoView({ block: 'start' }); };
    wire.append(button);
    return button;
  });
  function arrange() {
    const spread = Math.min(196, wire.clientWidth * .19);
    birds.forEach((b, i) => {
      const x = .5 + (i - 2) * spread / wire.clientWidth;
      b.style.left = x * 100 + '%';
      b.style.top = 'calc(var(--line) * ' + 3 * x * (1 - x) + ')';
    });
  }
  function select(i) {
    current = team[i];
    birds.forEach((b, j) => b.setAttribute('aria-pressed', String(i === j)));
    byId('team').style.setProperty('--tint', coveyBird.tint(current.name));
    byId('role').innerHTML = coveyBird(current.name, current.state, 80) + '<div><h2>' + current.name + '</h2><p>' + current.job + '</p></div>';
    byId('request').textContent = current.request;
    byId('reply').textContent = current.reply;
    byId('accept').hidden = byId('decline').hidden = false;
    byId('again').hidden = true;
  }
  function decide(accepted) {
    byId('reply').textContent = accepted ? current.done : 'Alles klar, ich halte hier an.';
    byId('accept').hidden = byId('decline').hidden = true;
    byId('again').hidden = false;
    byId('again').focus({ preventScroll: true });
  }
  byId('accept').onclick = () => decide(true);
  byId('decline').onclick = () => decide(false);
  byId('again').onclick = () => { select(team.indexOf(current)); byId('accept').focus({ preventScroll: true }); };
  new ResizeObserver(arrange).observe(wire);
  arrange();
  select(2);
})();
