'use strict';

(() => {
  const page = new EventSource('/api/desktop-page');
  let challenge;
  let pending = false;

  function visibleContent() {
    const content = document.querySelector('main');
    return document.visibilityState === 'visible' && content &&
      content.getClientRects().length > 0 && getComputedStyle(content).visibility === 'visible';
  }

  function acknowledge() {
    if (!challenge || pending || !visibleContent()) return;
    const attempt = challenge;
    pending = true;
    requestAnimationFrame(() => requestAnimationFrame(async () => {
      try {
        if (challenge !== attempt || !visibleContent()) return;
        const response = await fetch('/api/desktop-display-ack', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ challenge: attempt }),
          signal: AbortSignal.timeout(2000),
        });
        if ((response.ok || response.status === 409) && challenge === attempt) challenge = undefined;
      } catch { /* The connection can deliver the active challenge again. */ }
      finally {
        pending = false;
        if (challenge && challenge !== attempt) acknowledge();
      }
    }));
  }

  page.addEventListener('display', event => {
    challenge = event.data;
    acknowledge();
  });
  document.addEventListener('visibilitychange', acknowledge);
  window.addEventListener('pagehide', () => page.close(), { once: true });

  const loading = document.getElementById('loading');
  if (!loading) return;
  const failure = document.getElementById('failure');
  const status = document.getElementById('startup-status');
  const reason = document.getElementById('failure-reason');
  const feedback = document.getElementById('feedback');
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
  setInterval(checkStatus, 750);
  void checkStatus();
})();
