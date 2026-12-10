(() => {
  let audio = null;
  let serial = 0;
  function stop() {
    serial++;
    if (audio) { audio.pause(); audio.removeAttribute('src'); audio.load(); audio = null; }
  }
  function play(phase, index, volume) {
    if (!['install', 'active'].includes(phase) || !Number.isInteger(index) || index < 1 || index > 5) return;
    stop();
    const generation = serial;
    const base = `voices/${phase}_${String(index).padStart(2, '0')}`;
    const attempt = ext => {
      if (generation !== serial) return;
      const a = new Audio(`${base}.${ext}`);
      audio = a;
      a.volume = Number.isFinite(volume) ? Math.max(0, Math.min(1, volume)) : 0.55;
      let failed = false;
      const fail = () => {
        if (failed || generation !== serial || audio !== a) return;
        failed = true;
        a.pause();
        if (ext === 'ogg') attempt('mp3');
        else { audio = null; console.warn(`[rs-airbags voice] Missing or unplayable ${base}.ogg/.mp3`); }
      };
      a.addEventListener('error', fail, {once:true});
      a.addEventListener('ended', () => { if (audio === a) audio = null; }, {once:true});
      a.play().catch(fail);
    };
    attempt('ogg');
  }
  window.addEventListener('message', ({data}) => {
    if (!data || typeof data !== 'object') return;
    if (data.action === 'rsAirbagVoiceStop') stop();
    else if (data.action === 'rsAirbagVoicePlay') play(data.phase, data.index, data.volume);
  });
  window.addEventListener('pagehide', stop);
})();
