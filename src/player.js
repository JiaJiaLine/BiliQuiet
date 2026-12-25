(() => {
  if (window.__bq) return;
  let allowed = __INITIAL_ALLOWED__, compact = false, controls = true, hover = false;
  const contexts = new Set(), resumeMedia = new Set(), resumeContexts = new Set();
  const progress = new WeakMap();
  let activeVideo, playingRoot, lastResumeError = null;
  let pointerAtControls = false, inlineOnly = false;
  // Compact modes own the presentation so detached players cannot bypass hover.
  const pip = HTMLVideoElement.prototype.requestPictureInPicture;
  if (pip) HTMLVideoElement.prototype.requestPictureInPicture = function(...args) {
    return inlineOnly ? Promise.reject(new DOMException('Use the inline small window', 'NotAllowedError')) : pip.apply(this,args);
  };
  const setPresentation = HTMLVideoElement.prototype.webkitSetPresentationMode;
  if (setPresentation) HTMLVideoElement.prototype.webkitSetPresentationMode = function(mode) {
    return setPresentation.call(this,inlineOnly && mode !== 'inline' ? 'inline' : mode);
  };
  function exitDetachedPresentation() {
    if (document.pictureInPictureElement) document.exitPictureInPicture?.().catch(()=>{});
    if (document.fullscreenElement) document.exitFullscreen?.().catch(()=>{});
    document.querySelectorAll('video').forEach(v=>{
      if (v.webkitPresentationMode && v.webkitPresentationMode !== 'inline') {
        try {setPresentation?.call(v,'inline');} catch (_) {}
      }
    });
  }
  function syncControls() {
    const show = controls && (!hover || pointerAtControls);
    document.documentElement?.classList.toggle('bq-clean',compact && !show);
    document.documentElement?.classList.toggle('bq-hover',compact && hover);
  }
  document.addEventListener('mousemove',e=>{
    pointerAtControls = e.clientY >= innerHeight - Math.min(72,innerHeight*0.3);
    syncControls();
  },true);
  document.addEventListener('mouseleave',()=>{pointerAtControls=false;syncControls();},true);
  document.addEventListener('enterpictureinpicture',()=>{if(inlineOnly)exitDetachedPresentation();},true);
  document.addEventListener('webkitpresentationmodechanged',()=>{if(inlineOnly)exitDetachedPresentation();},true);
  function syncPauseOverlay() {
    const v = activeVideo, sample = v && progress.get(v);
    const playing = compact && allowed && v && !v.paused && !v.ended && !v.error && v.readyState >= 3 && sample?.advanced && performance.now()-sample.at < 1500;
    const root = playing ? v.closest('.bpx-player-container,#bilibili-player,.live-player-mounter') : null;
    if (playingRoot !== root) {playingRoot?.classList.remove('bq-hover-playing');playingRoot = root;}
    playingRoot?.classList.add('bq-hover-playing');
  }
  // A resolved play() alone does not prove playback. Wait for media time to move,
  // and restore the site's status UI immediately on pause, buffering or error.
  for (const event of ['timeupdate','playing','pause','waiting','stalled','ended','error','emptied','seeking']) {
    document.addEventListener(event, e => {
      const v = e.target;
      if (!(v instanceof HTMLVideoElement)) return;
      const old = progress.get(v);
      const advanced = event === 'timeupdate' && old && Math.abs(v.currentTime-old.time) > 0.01;
      progress.set(v, {time:v.currentTime,at:performance.now(),advanced:!!advanced});
      syncPauseOverlay();
    }, true);
  }
  const originalPlay = HTMLMediaElement.prototype.play;
  HTMLMediaElement.prototype.play = function(...args) {
    if (!allowed) return Promise.reject(new DOMException('Playback is paused by the window', 'NotAllowedError'));
    return originalPlay.apply(this, args);
  };
  for (const key of ['AudioContext', 'webkitAudioContext']) {
    const Original = window[key];
    if (!Original || Original.__bqWrapped) continue;
    const wrapped = new Proxy(Original, {construct(Target, args) {
      const context = Reflect.construct(Target, args); contexts.add(context);
      const resume = context.resume.bind(context);
      context.resume = () => allowed ? resume() : Promise.reject(new DOMException('Window paused', 'NotAllowedError'));
      if (!allowed) context.suspend().catch(() => {});
      return context;
    }});
    wrapped.__bqWrapped = true;
    window[key] = wrapped;
  }
  document.addEventListener('play', e => { if (!allowed && e.target instanceof HTMLMediaElement) e.target.pause(); }, true);
  let style;
  function ensureStyle() {
    if (style?.isConnected) return;
    style = document.createElement('style');
    style.textContent = `
      html.bq-compact,html.bq-compact body{margin:0!important;padding:0!important;overflow:hidden!important;background:#000!important;min-width:0!important;}
      .bq-hidden{display:none!important;}
      .bq-ancestor{transform:none!important;filter:none!important;perspective:none!important;contain:none!important;will-change:auto!important;overflow:visible!important;min-width:0!important;background:#000!important;border:0!important;outline:0!important;box-shadow:none!important;}
      .bq-ancestor::before,.bq-ancestor::after,.bq-root::before,.bq-root::after{display:none!important;}
      .bq-root{position:fixed!important;inset:0!important;width:100vw!important;height:100vh!important;max-width:none!important;max-height:none!important;min-width:0!important;min-height:0!important;margin:0!important;padding:0!important;border:0!important;outline:0!important;box-shadow:none!important;box-sizing:border-box!important;background:#000!important;z-index:2147483000!important;}
      video.bq-root,.bq-root video{object-fit:contain!important;}
      .bq-root .bpx-player-primary-area,.bq-root .bpx-player-video-area,.bq-root .bpx-player-video-perch{width:100%!important;height:100%!important;min-height:0!important;}
      /* Remove layout space, not just the opacity of the sending bar. */
      .bq-root .bpx-player-primary-area{display:block!important;position:relative!important;}
      .bq-root .bpx-player-video-area,.bq-root .bpx-player-video-perch{position:absolute!important;inset:0!important;flex:none!important;}
      .bq-root .bpx-player-video-wrap{position:relative!important;width:100%!important;height:100%!important;min-width:0!important;min-height:0!important;max-width:none!important;max-height:none!important;border:0!important;padding:0!important;margin:0!important;box-sizing:border-box!important;}
      .bq-root .bpx-player-sending-area{display:none!important;}
      /* Bilibili's in-page Mini overlay, not the browser PiP window. */
      .bq-root .bpx-player-mini-warp{display:none!important;pointer-events:none!important;}
      .bq-root .bpx-player-dm-wrap,.bq-root .bilibili-player-video-danmaku{width:100%!important;height:100%!important;}
      html.bq-clean .bpx-player-control-wrap,html.bq-clean .bpx-player-top-wrap,html.bq-clean .bpx-player-sending-bar,
      
      html.bq-clean .bilibili-player-video-control,html.bq-clean .control-area,html.bq-clean .control-panel,
      html.bq-clean .web-player-controller-wrap,html.bq-clean .web-player-controller-mask,
      
      html.bq-clean .web-player-top-bar,html.bq-clean .web-player-bottom-bar{opacity:0!important;visibility:hidden!important;pointer-events:none!important;}
      .bq-hover-playing .bpx-player-state-wrap,
      .bq-hover-playing .bilibili-player-video-state,
      .bq-hover-playing .web-player-icon-roomStatus,
      .bq-hover-playing .web-player-icon-roomStatus-wrapper{opacity:0!important;visibility:hidden!important;pointer-events:none!important;}
      html.bq-clean video::-webkit-media-controls{opacity:0!important;visibility:hidden!important;pointer-events:none!important;}
    `;
    (document.head || document.documentElement)?.appendChild(style);
  }
  let marked, lastVideoSize = '', lastViewport = '', resizePending = false;
  let miniObserver, miniFrame = 0, miniAttempts = 0, lastMiniAttempt = -Infinity;
  function leaveSiteMini(root) {
    if (!compact || !root?.matches('.bpx-player-container[data-screen="mini"]')) return;
    const close = root.querySelector('.bpx-player-mini-warp .bpx-player-mini-close');
    if (!close || miniAttempts >= 3 || performance.now()-lastMiniAttempt < 1000) return;
    // Verified site's mini-close handler only exits Mini (reqStatue(null));
    // never click the center play/pause button or a generic dialog close.
    miniAttempts++;lastMiniAttempt=performance.now();close.click();
  }
  function observeSiteMini(root) {
    miniObserver?.disconnect();
    miniObserver=new MutationObserver(()=>{
      if (!compact || !root.matches('.bpx-player-container[data-screen="mini"]')) return;
      if (miniFrame) return;
      miniFrame=requestAnimationFrame(()=>{miniFrame=0;leaveSiteMini(root);});
    });
    miniObserver.observe(root,{attributes:true,attributeFilter:['data-screen'],childList:true,subtree:true});
  }
  function notifyViewport() {
    const key = [innerWidth,innerHeight,compact].join(':');
    if (key === lastViewport || resizePending) return;
    resizePending=true;
    requestAnimationFrame(()=>{
      resizePending=false;lastViewport=[innerWidth,innerHeight,compact].join(':');
      // Ask the site's renderer to recalculate tracks without clearing canvas
      // backing stores or rewriting individual moving-comment transforms.
      window.dispatchEvent(new Event('resize'));
    });
  }
  const overrides = new Map();
  function override(element, values) {
    let saved = overrides.get(element);
    if (!saved) { saved = new Map(); overrides.set(element, saved); }
    for (const [name, value] of Object.entries(values)) {
      if (!saved.has(name)) saved.set(name, [element.style.getPropertyValue(name), element.style.getPropertyPriority(name)]);
      if (element.style.getPropertyValue(name) !== value || element.style.getPropertyPriority(name) !== 'important') element.style.setProperty(name, value, 'important');
    }
  }
  function reportVideoSize(video) {
    if (!video || !video.videoWidth || !video.videoHeight) return;
    const key = video.videoWidth + ':' + video.videoHeight;
    if (key === lastVideoSize) return;
    lastVideoSize = key;
    window.webkit?.messageHandlers?.bqReady?.postMessage({type:'videoSize',width:video.videoWidth,height:video.videoHeight});
  }
  function restore() {
    miniObserver?.disconnect();miniObserver=null;
    if(miniFrame)cancelAnimationFrame(miniFrame);miniFrame=0;
    overrides.forEach((saved, element) => saved.forEach(([value, priority], name) => {
      if (value) element.style.setProperty(name, value, priority); else element.style.removeProperty(name);
    }));
    overrides.clear();
    document.querySelectorAll('.bq-hidden,.bq-ancestor,.bq-root').forEach(e=>e.classList.remove('bq-hidden','bq-ancestor','bq-root'));
    document.documentElement?.classList.remove('bq-compact'); marked = null;
  }
  function crop() {
    ensureStyle();
    if (!document.documentElement) return;
    const list = [...document.querySelectorAll('video')];
    const video = list.filter(v=>v.videoWidth>0 && v.videoHeight>0).sort((a,b)=>b.videoWidth*b.videoHeight-a.videoWidth*a.videoHeight)[0] || list.find(v=>v.readyState>0) || list[0];
    activeVideo=video;syncPauseOverlay();
    reportVideoSize(video);
    if (!compact) {notifyViewport();return;}
    const live = document.querySelector('.live-player-mounter');
    const playerRoot = video?.closest('.bpx-player-container') || video?.closest('#bilibili-player') || video?.closest('.live-player-mounter') || (live?.querySelector('video,canvas') ? live : null) || video?.parentElement;
    // Retain the sibling danmaku layers and a stable coordinate system.
    const root = playerRoot;
    if (marked && !marked.isConnected) restore();
    if (!root || root===document.body) return;
    if (marked!==root) {restore();marked=root;observeSiteMini(root);}
    document.documentElement.classList.add('bq-compact');root.classList.add('bq-root');
    leaveSiteMini(root);
    override(root, {position:'fixed',top:'0px',left:'0px',right:'0px',bottom:'0px',width:'100vw',height:'100vh','max-width':'none','max-height':'none','min-width':'0px','min-height':'0px',margin:'0px',padding:'0px',border:'0px',outline:'0px','box-shadow':'none','box-sizing':'border-box',background:'#000',transform:'none','aspect-ratio':'auto','object-fit':'contain'});
    if (video && root !== video) override(video, {position:'absolute',top:'0px',left:'0px',width:'100%',height:'100%','max-width':'none','max-height':'none',margin:'0px',padding:'0px',border:'0px','box-sizing':'border-box',transform:'none','object-fit':'contain'});
    let child=root;
    for(let parent=root.parentElement;parent&&parent!==document.documentElement;parent=parent.parentElement){
      parent.classList.add('bq-ancestor');
      [...parent.children].forEach(s=>{if(s!==child&&!['SCRIPT','STYLE','LINK'].includes(s.tagName))s.classList.add('bq-hidden');});child=parent;
    }
    notifyViewport();
  }
  function setAllowed(value, play) {
    allowed = value;
    if (!value) {
      document.querySelectorAll('video,audio').forEach(m=>{if(!m.paused)resumeMedia.add(m);m.pause();});
      contexts.forEach(c=>{if(c.state==='running'){resumeContexts.add(c);c.suspend().catch(()=>{});}});
    } else if (play) {
      const media = resumeMedia.size ? [...resumeMedia] : [...document.querySelectorAll('video,audio')];
      lastResumeError=null;
      media.filter(m=>m.isConnected).forEach(m=>originalPlay.call(m).catch(error=>{lastResumeError=error.name;syncPauseOverlay();}));resumeMedia.clear();
      resumeContexts.forEach(c=>c.resume().catch(()=>{}));resumeContexts.clear();
    }
    syncPauseOverlay();
  }
  window.__bq = {
    setAllowed,
    inlineOnly(value) {inlineOnly=value;if(value)exitDetachedPresentation();},
    presentation(c, show, isHover=false) {
      const changed = compact !== c || hover !== isHover;
      compact=c;controls=show;hover=isHover;inlineOnly=c;
      if (changed) {pointerAtControls=false;miniAttempts=0;lastMiniAttempt=-Infinity;if(compact)exitDetachedPresentation();}
      if (!controls) pointerAtControls=false;
      lastVideoSize="";if(!compact)restore();crop();syncControls();
    },
    status(){return {allowed,lastResumeError,siteMiniExitAttempts:miniAttempts,pauseOverlayHidden:!!playingRoot,media:[...document.querySelectorAll('video,audio')].map(v=>({paused:v.paused,time:v.currentTime})),contexts:[...contexts].map(c=>c.state),cropped:!!marked?.isConnected};}
  };
  window.addEventListener('pagehide',()=>setAllowed(false,false));
  window.addEventListener('pageshow',()=>{lastVideoSize='';crop();window.webkit?.messageHandlers?.bqReady?.postMessage('ready');});
  document.addEventListener('DOMContentLoaded',()=>{crop();setAllowed(allowed,false);});
  document.addEventListener('loadedmetadata', crop, true);
  document.addEventListener('resize', crop, true);
  setInterval(crop,700);
  window.webkit?.messageHandlers?.bqReady?.postMessage('ready');
})();
