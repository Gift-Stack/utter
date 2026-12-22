const samples = [
  {
    said: '{um} {so} can you send the deck to {toon} {day} before thursday, I\'d like his notes on the pricing slide',
    typed: 'Can you send the deck to Tunde before Thursday? I\'d like his notes on the pricing slide.',
    logo: 'claude', by: 'Claude Code',
  },
  {
    said: '{hey} Sam can we move the review to {thursday} {no} {actually} friday, the onboarding copy isn\'t ready yet, thanks',
    typed: 'Hi Sam,\n\nCan we move the review to Friday? The onboarding copy isn\'t ready yet.\n\nThanks',
    logo: 'codex', by: 'Codex',
  },
  {
    said: '{uh} write a function that takes the history entries and groups them by day, newest first, and returns {like} a title for each group',
    typed: 'Write a function that takes the history entries, groups them by day (newest first), and returns a title for each group.',
    logo: 'antigravity', by: 'Antigravity',
  },
];

const reduceMotion = matchMedia('(prefers-reduced-motion: reduce)');

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text != null) node.textContent = text;
  return node;
}

function setUpPad() {
  const pad = document.querySelector('.pad');
  if (!pad) return;
  const said = pad.querySelector('.said');
  const typed = pad.querySelector('.typed-text');
  const by = pad.querySelector('.by');
  const sheet = pad.querySelector('.pad-sheet');
  let timers = [];

  function render(sample) {
    const words = sample.said.split(' ');
    let cutIndex = 0;
    said.replaceChildren(...words.flatMap((token, i) => {
      const cut = token.startsWith('{') && token.endsWith('}');
      const word = el('span', cut ? 'w cut' : 'w', cut ? token.slice(1, -1) : token);
      word.style.setProperty('--i', i);
      if (cut) word.style.setProperty('--k', cutIndex++);
      return i === 0 ? [word] : [document.createTextNode(' '), word];
    }));
    typed.replaceChildren(...sample.typed.split('\n\n').map(paragraph => {
      const p = el('p');
      paragraph.split('\n').forEach((line, i) => {
        if (i) p.append(el('br'));
        p.append(line);
      });
      return p;
    }));
    const logo = el('img');
    logo.src = `/assets/logos/${sample.logo}.png`;
    logo.width = logo.height = 16;
    logo.alt = '';
    by.replaceChildren(logo, `Cleaned by ${sample.by}`);
    return words.length;
  }

  function play(index) {
    timers.forEach(clearTimeout);
    timers = [];
    const wordCount = render(samples[index]);
    if (reduceMotion.matches) {
      pad.dataset.phase = 'done';
      return;
    }
    const listen = wordCount * 55 + 450;
    pad.dataset.phase = 'listen';
    timers.push(setTimeout(() => { pad.dataset.phase = 'clean'; }, listen));
    timers.push(setTimeout(() => { pad.dataset.phase = 'typed'; }, listen + 650));
    timers.push(setTimeout(() => { pad.dataset.phase = 'done'; }, listen + 1350));
  }

  const tabs = [...pad.querySelectorAll('[role="tab"]')];
  tabs.forEach((tab, index) => {
    tab.addEventListener('click', () => {
      tabs.forEach(t => {
        const selected = t === tab;
        t.setAttribute('aria-selected', String(selected));
        t.tabIndex = selected ? 0 : -1;
      });
      sheet.setAttribute('aria-labelledby', tab.id);
      play(index);
    });
  });
  arrowKeys(tabs);

  if (pad.dataset.phase !== 'ready') return;
  if (!('IntersectionObserver' in window)) return play(0);
  const watcher = new IntersectionObserver(entries => {
    if (!entries.some(e => e.isIntersecting)) return;
    watcher.disconnect();
    play(0);
  }, { threshold: 0.4 });
  watcher.observe(pad);
}

function setUpInstallTabs() {
  const tabs = [...document.querySelectorAll('.install-tabs [role="tab"]')];
  tabs.forEach(tab => {
    tab.addEventListener('click', () => {
      tabs.forEach(t => {
        const selected = t === tab;
        t.setAttribute('aria-selected', String(selected));
        t.tabIndex = selected ? 0 : -1;
        document.getElementById(t.getAttribute('aria-controls')).hidden = !selected;
      });
    });
  });
  arrowKeys(tabs);
}

function arrowKeys(tabs) {
  tabs.forEach((tab, index) => {
    tab.addEventListener('keydown', event => {
      const step = { ArrowRight: 1, ArrowLeft: -1 }[event.key];
      if (!step) return;
      event.preventDefault();
      const next = tabs[(index + step + tabs.length) % tabs.length];
      next.focus();
      next.click();
    });
  });
}

function setUpCopyButtons() {
  document.querySelectorAll('.copy').forEach(button => {
    let reset;
    button.addEventListener('click', async () => {
      try {
        await navigator.clipboard.writeText(button.dataset.copy);
        button.textContent = 'Copied';
      } catch {
        const code = button.previousElementSibling;
        getSelection().selectAllChildren(code);
        button.textContent = 'Press ⌘C';
      }
      button.dataset.done = '';
      clearTimeout(reset);
      reset = setTimeout(() => {
        button.textContent = 'Copy';
        delete button.dataset.done;
      }, 1800);
    });
  });
}

setUpPad();
setUpInstallTabs();
setUpCopyButtons();
