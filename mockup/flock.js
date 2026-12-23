// The same little flock appears on the wire, in conversations and in calls.
const coveyBird = (() => {
  const plumage = {
    Mira:  ['#ffd862', '#eba22f', '#fff1aa', 0],
    Ada:   ['#87c6ff', '#458ddd', '#c4e6ff', 1],
    Egon:  ['#b2d889', '#6fa565', '#e3efaf', 2],
    Tomke: ['#c5adfa', '#9279dc', '#e2d4ff', 3],
    Runa:  ['#ff9978', '#e36346', '#ffd2aa', 1],
    Jonte: ['#ffb4c6', '#e68297', '#ffe4dc', 0],
    Fenja: ['#8edaca', '#55a29e', '#cff3e1', 2],
    Malte: ['#ffb367', '#de8040', '#ffe2bc', 3]
  };
  const bodies = [
    'M10 58C10 35 25 15 51 15S90 37 90 60C90 80 74 89 49 89S10 79 10 58Z',
    'M14 59C14 40 27 9 50 9C74 9 87 41 87 61C87 81 72 89 49 89S14 79 14 59Z',
    'M7 62C7 38 24 22 49 22C73 22 93 41 93 63C93 82 75 89 50 89S7 80 7 62Z',
    'M16 65Q13 13 51 13C75 13 86 31 86 62Q86 89 51 89Q17 89 16 65Z'
  ];
  const tufts = [
    'M48 18Q41 1 36 7Q33 12 48 18M49 18Q53 2 58 7Q62 12 49 18',
    'M48 12Q42 1 37 4Q33 8 48 12',
    'M46 25Q32 17 36 12Q41 8 46 25M49 25Q45 7 53 9Q58 12 49 25',
    'M47 16Q51 2 58 5Q61 10 47 16'
  ];
  let count = 0;
  function bird(name, state = 'working', size = '100%') {
    const [main, shade, light, shape] = plumage[name] || plumage.Ada;
    const id = 'plume-' + ++count;
    const asleep = state === 'sleeping' || state === 'killed';
    const flip = ['Egon','Tomke','Runa'].includes(name);
    const y = [43,39,49,42][shape];
    const eyes = asleep
      ? '<path d="M37 1q4 5 8 0m17 0q4 5 8 0" fill="none" stroke="#26231d" stroke-width="2.7" stroke-linecap="round"/>'
      : '<g class="look"><g class="blink"><ellipse cx="41" rx="3.3" ry="5.6"/><ellipse cx="66" rx="3.3" ry="5.6"/></g></g>';
    return `<svg class="pip z-${state}" aria-hidden="true" width="${size}" height="${size}" viewBox="0 0 100 100" style="--delay:-${shape + .5}s">
      <defs><radialGradient id="${id}" cx=".37" cy=".29" r=".77">
        <stop stop-color="${light}" stop-opacity=".85"/><stop offset=".39" stop-color="${main}"/><stop offset="1" stop-color="${shade}"/>
      </radialGradient></defs>
      <g transform="${flip ? 'translate(100 0) scale(-1 1)' : ''}"><g class="hop">
        <path d="M40 85l-1 10h-3m24-10 2 10h4" stroke="#49372b" stroke-linecap="round" stroke-width="3.4"/>
        <g class="plume">
          <path class="tuft" fill="${main}" d="${tufts[shape]}"/>
          <path fill="${main}" d="${bodies[shape]}"/>
          <path fill="url(#${id})" opacity=".56" d="${bodies[shape]}"/>
          <path class="wing" fill="${shade}" d="M28 54C23 48 10 55 6 68Q5 73 13 72Q23 70 28 54"/>
          <path class="tip" fill="${shade}" d="M78 53Q89 49 95 69Q96 74 89 71Q79 67 78 53"/>
          <g transform="translate(0 ${y + (asleep ? 6 : 0)})" fill="#211e1a">
            ${eyes}
            <path class="jaw" fill="#f98331" stroke="#cc5e25" stroke-width=".8" d="M47 6Q54 -1 60 6L54 11Q53 12 47 6Z"/>
            <path fill="#ffa541" d="M47 6Q54 -1 60 6Z"/>
            <ellipse fill="#ef754a" opacity=".38" cx="33" cy="8" rx="5" ry="2.6"/>
            <ellipse fill="#ef754a" opacity=".38" cx="73" cy="8" rx="5" ry="2.6"/>
          </g>
          <path d="${['M41 69l3 3m5-5 3 4m5-4 2 3m5-2 1 1M48 77l2 1m5-2 2 2','M43 69q3 4 6 0m3-2q3 5 6 0m3 1q2 3 4 0','M41 72l2-2m6 3 1-3m6 3 2-3m5 1 2-2','M44 68l2 4m5-5 2 4m5-4 2 4'][shape]}" fill="none" stroke="${light}" opacity=".72" stroke-width="2.7" stroke-linecap="round"/>
        </g>
      </g></g>
      ${state === 'sleeping' ? '<g class="snore" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M76 24h6l-6 7h6"/><path d="M85 9h8l-8 9h8"/></g>' : ''}
      ${state === 'thinking' ? '<g class="ponder" fill="currentColor"><circle cx="80" cy="21" r="2"/><circle cx="86" cy="14" r="3"/><circle cx="94" cy="7" r="4"/></g>' : ''}
      ${state === 'killed' ? '<circle cx="83" cy="82" r="14" fill="#af3831"/><path d="M76 82h14" stroke="white" stroke-width="4"/>' : ''}
    </svg>`;
  }
  // An agent's plumage also tints the places that belong to it.
  bird.tint = name => (plumage[name] || plumage.Ada)[0];
  return bird;
})();

// Light or dark is one choice for the website, the app and the live view.
const coveyTheme = (() => {
  const root = document.documentElement;
  const icon = '<svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path fill="currentColor" d="M12 3a9 9 0 0 1 0 18Z"/></svg>';
  function set(dark) {
    root.dataset.theme = dark ? 'dark' : 'light';
    document.querySelectorAll('[data-theme-toggle]').forEach(b => b.setAttribute('aria-pressed', String(dark)));
    try { localStorage.setItem('covey-theme', dark ? 'dark' : 'light'); } catch (e) {}
  }
  function toggle() { set(root.dataset.theme !== 'dark'); }
  let saved = null;
  try { saved = localStorage.getItem('covey-theme'); } catch (e) {}
  if (saved) root.dataset.theme = saved;
  document.addEventListener('DOMContentLoaded', () => {
    document.querySelectorAll('[data-theme-toggle]').forEach(b => {
      b.innerHTML = icon;
      b.setAttribute('aria-pressed', String(root.dataset.theme === 'dark'));
      b.addEventListener('click', toggle);
    });
  });
  return { toggle };
})();
