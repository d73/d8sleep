'use strict';

const loading = document.getElementById('loading');
const failure = document.getElementById('failure');
const status = document.getElementById('startup-status');
const reason = document.getElementById('failure-reason');
const feedback = document.getElementById('feedback');
const page = new EventSource('/api/desktop-page');
let started = performance.now();
let phase = 'starting';
let checking = false;

function showState(next) {
  if (next === 'starting' && phase !== 'starting') started = performance.now();
  phase = next;
  loading.hidden = phase !== 'starting';
  failure.hidden = phase === 'starting';
  if (phase === 'starting') {
    status.textContent = performance.now() - started < 4000 ? 'Waiting for local server' : 'Still starting…';
  } else {
    reason.textContent = phase === 'timeout'
      ? "The local server didn't respond within 15 seconds."
      : 'The local server could not finish starting.';
  }
}

async function checkStatus() {
  if (checking) return;
  checking = true;
  try {
    const result = await fetch('/api/desktop-startup', { signal: AbortSignal.timeout(2000) });
    if (!result.ok) throw Error();
    const { phase: reported } = await result.json();
    if (reported === 'ready') {
      location.reload();
    } else if (['starting', 'failed', 'timeout'].includes(reported)) {
      showState(reported);
    }
  } catch {
    if (phase === 'starting' && performance.now() - started >= 15000) showState('timeout');
  } finally {
    checking = false;
  }
}

document.getElementById('check-again').addEventListener('click', checkStatus);
document.getElementById('copy-log').addEventListener('click', async () => {
  try {
    await navigator.clipboard.writeText('data/logs/d8sleep-server-error.log');
    feedback.textContent = 'Log path copied.';
  } catch {
    feedback.textContent = "Couldn't copy the log path.";
  }
});
window.addEventListener('pagehide', () => page.close(), { once: true });
setInterval(checkStatus, 750);
void checkStatus();
