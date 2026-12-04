import Foundation

/// What a page is playing, as its media script reports it. Chromium (CEF) tells embedders
/// nothing about sound, so both engines learn it from the page's audio and video elements.
struct MediaState: Equatable {
    var isPlaying: Bool
    var hasVideo: Bool
    /// The Media Session title, or the page title.
    var title: String
    var artist: String
    var artwork: URL?
    /// The page handles next and previous track (playlists, music sites).
    var canGoNext: Bool
    var canGoPrevious: Bool
    var canPictureInPicture: Bool
}

/// A video call in a page (Meet, Zoom, Teams, or any page using the camera or microphone):
/// whether the microphone and camera are on.
struct CallState: Equatable {
    var isMicOn: Bool
    var isCameraOn: Bool
    /// The page has a camera, not just a microphone.
    var hasCamera: Bool
}

/// A media script message: nothing is playing or paused part way, the media's state, or the
/// page has video in a codec this engine can't play (H.264 or AAC in prebuilt Chromium).
enum MediaMessage: Equatable {
    case idle
    case media(MediaState)
    case unsupportedCodec
    /// A call started or changed; nil when it ended.
    case call(CallState?)

    static func parse(_ json: String) -> MediaMessage? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        if object["unsupported"] as? Bool == true { return .unsupportedCodec }
        if let inCall = object["call"] as? Bool {
            guard inCall else { return .call(nil) }
            return .call(CallState(isMicOn: object["mic"] as? Bool ?? false,
                                   isCameraOn: object["cam"] as? Bool ?? false,
                                   hasCamera: object["hasCam"] as? Bool ?? false))
        }
        guard let active = object["active"] as? Bool else { return nil }
        guard active else { return .idle }
        let artwork = (object["artwork"] as? String).flatMap(URL.init(string:))
            .flatMap { ["https", "http", "data"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
        return .media(MediaState(isPlaying: object["playing"] as? Bool ?? false,
                                 hasVideo: object["video"] as? Bool ?? false,
                                 title: object["title"] as? String ?? "",
                                 artist: object["artist"] as? String ?? "",
                                 artwork: artwork,
                                 canGoNext: object["next"] as? Bool ?? false,
                                 canGoPrevious: object["previous"] as? Bool ?? false,
                                 canPictureInPicture: object["pip"] as? Bool ?? false))
    }
}

/// What the tab's speaker button and the mini player ask the page to do.
enum MediaCommand: String {
    case play, pause, toggle
    case next = "nexttrack"
    case previous = "previoustrack"
    /// Mutes the page's media elements. Chromium mutes the whole tab instead.
    case mute, unmute
    case pictureInPicture = "pip"
    /// Turns a call's microphone or camera on or off.
    case toggleMicrophone = "mic"
    case toggleCamera = "cam"
}

/// The script Embark puts in each page's main frame to see what plays with sound and to
/// control it from the sidebar. Muted autoplay videos don't count.
enum MediaScript {
    /// Chromium pages report through the console; Embark swallows lines with this prefix.
    static let consolePrefix = "\u{1}embark-media:"

    static func source(for channel: LoginScript.Channel) -> String {
        let send = switch channel {
        case .console: "console.log(\(LoginScript.literal(consolePrefix)) + m)"
        case .webKit: "window.webkit.messageHandlers.embarkMedia.postMessage(m)"
        }
        return """
        (() => {
          if (window.__embarkMedia) return;
          const send = (m) => { try { \(send); } catch (e) {} };
          const handlers = {};
          const extra = new Set();
          const events = ['play', 'playing', 'pause', 'ended', 'emptied', 'volumechange', 'loadedmetadata'];
          let muted = false, last = null, sent = '', timer = 0, metaPoll = 0;
          const session = navigator.mediaSession;
          const isMedia = (e) => e instanceof HTMLMediaElement;
          const audible = (e) => (!e.muted || e.__embarkMuted) && e.volume > 0;
          const all = () => {
            const list = [...document.querySelectorAll('video, audio')];
            extra.forEach((e) => { if (!e.isConnected) list.push(e); });
            return list;
          };
          const alive = (e) => e && !e.ended && e.currentSrc && (e.isConnected || extra.has(e));
          const muteElement = (e) => { if (!e.muted) { e.muted = true; e.__embarkMuted = true; } };
          const syncMetaPoll = () => {
            if (last && !metaPoll) { metaPoll = setInterval(() => { if (last) report(); else syncMetaPoll(); }, 2000); }
            else if (!last && metaPoll) { clearInterval(metaPoll); metaPoll = 0; }
          };
          const report = () => {
            timer = 0;
            const playing = all().filter((e) => !e.paused && !e.ended && audible(e));
            const e = playing.includes(last) ? last : (playing[0] || (alive(last) ? last : null));
            last = e;
            syncMetaPoll();
            let m = { active: false };
            if (e) {
              const meta = session && session.metadata;
              const art = meta && meta.artwork && meta.artwork.length ? meta.artwork[meta.artwork.length - 1].src : '';
              let artwork = '';
              try { artwork = art ? new URL(art, location.href).href : ''; } catch (err) {}
              const video = e.tagName === 'VIDEO' && e.videoWidth > 0;
              m = {
                active: true, playing: playing.length > 0, video,
                title: (meta && meta.title) || document.title || '', artist: (meta && meta.artist) || '', artwork,
                next: !!handlers.nexttrack, previous: !!handlers.previoustrack,
                pip: video && (!!document.pictureInPictureEnabled || typeof e.webkitSetPresentationMode === 'function'),
              };
            }
            const json = JSON.stringify(m);
            if (json !== sent) { sent = json; send(json); }
          };
          const schedule = () => { if (!timer) timer = setTimeout(report, 60); };
          const onEvent = (ev) => {
            const e = ev.target;
            if (!isMedia(e)) return;
            if (ev.type === 'play' && muted) muteElement(e);
            if ((ev.type === 'play' || ev.type === 'playing') && audible(e)) last = e;
            if ((ev.type === 'ended' || ev.type === 'emptied') && !e.isConnected) extra.delete(e);
            schedule();
          };
          events.forEach((t) => document.addEventListener(t, onEvent, true));
          // Audio made with `new Audio()` never joins the document, so its events don't reach it.
          const watch = (e) => {
            if (e.isConnected || extra.has(e)) return;
            extra.add(e);
            events.forEach((t) => e.addEventListener(t, onEvent));
          };
          const proto = HTMLMediaElement.prototype, originalPlay = proto.play;
          proto.play = function () { watch(this); if (muted) muteElement(this); return originalPlay.apply(this, arguments); };
          if (session && session.setActionHandler) {
            const set = session.setActionHandler.bind(session);
            session.setActionHandler = (action, handler) => { set(action, handler); handlers[action] = handler; schedule(); };
          }
          window.__embarkMedia = (cmd) => {
            const e = alive(last) ? last : null;
            if (cmd === 'mute') { muted = true; all().forEach(muteElement); }
            else if (cmd === 'unmute') {
              muted = false;
              all().forEach((x) => { if (x.__embarkMuted) { x.muted = false; x.__embarkMuted = false; } });
            } else if (cmd === 'play' || cmd === 'pause' || cmd === 'toggle') {
              const play = cmd === 'play' || (cmd === 'toggle' && (!e || e.paused));
              const action = play ? 'play' : 'pause';
              if (e) { if (play) { const p = e.play(); if (p) p.catch(() => {}); } else e.pause(); }
              else if (handlers[action]) handlers[action]({ action });
            } else if (cmd === 'nexttrack' || cmd === 'previoustrack') {
              if (handlers[cmd]) handlers[cmd]({ action: cmd });
            } else if (cmd === 'pip' && e) {
              const fallback = () => { if (e.webkitSetPresentationMode) e.webkitSetPresentationMode('picture-in-picture'); };
              if (document.pictureInPictureElement) document.exitPictureInPicture();
              else if (e.requestPictureInPicture) e.requestPictureInPicture().catch(fallback);
              else fallback();
            }
            schedule();
          };
          // Without H.264 (prebuilt Chromium), notice video that needs it: a media element that
          // fails on an MP4 or HLS source, or a site that asks for H.264 and never for VP9 or AV1.
          const probe = document.createElement('video');
          if (probe.canPlayType('video/mp4; codecs="avc1.42E01E"') === '') {
            let flagged = false, askedH264 = false, hasOther = false;
            const flag = () => { if (!flagged) { flagged = true; send(JSON.stringify({ unsupported: true })); } };
            const isH264 = (t) => /avc1|avc3|mp4a|video\\/mp4|mpegurl/i.test(String(t));
            const isOther = (t) => /vp8|vp9|vp09|av01|opus|webm/i.test(String(t));
            const mp4 = (s) => s && /\\.(mp4|m4v|mov|m3u8)(\\?|#|$)|video\\/mp4|mpegurl/i.test(s);
            const check = (e) => {
              // A failed <source> reports on itself, not on its video.
              if (e instanceof HTMLSourceElement) { if (isMedia(e.parentElement) && (mp4(e.src) || mp4(e.type))) flag(); return; }
              if (!isMedia(e) || !e.error || (e.error.code !== 3 && e.error.code !== 4)) return;
              if ([e.currentSrc, e.src].some(mp4)) flag();
            };
            document.addEventListener('error', (ev) => check(ev.target), true);
            // Chromium runs this script once the page has loaded, so look at what failed before.
            all().forEach(check);
            const MS = window.MediaSource;
            if (MS) {
              const supported = MS.isTypeSupported.bind(MS);
              MS.isTypeSupported = (type) => {
                const ok = supported(type);
                if (ok && isOther(type)) hasOther = true;
                if (!ok && isH264(type) && !askedH264) {
                  askedH264 = true;
                  setTimeout(() => { if (!hasOther && document.querySelector('video')) flag(); }, 2500);
                }
                return ok;
              };
              const add = MS.prototype.addSourceBuffer;
              MS.prototype.addSourceBuffer = function (type) {
                try { return add.apply(this, arguments); } catch (err) { if (isH264(type)) flag(); throw err; }
              };
            }
          }
          // Calls: the camera and microphone tracks the page asked for, and Meet's own buttons,
          // so the mini player can mute a call from another tab. Meet's buttons are pressed
          // (its UI stays right); elsewhere the tracks themselves are turned off.
          const tracks = new Set();
          const isMeet = location.hostname === 'meet.google.com';
          let callPoll = 0;
          const ensureCallPoll = () => {
            if (callPoll) return;
            callPoll = setInterval(() => {
              if (tracks.size || callSent.includes('true') || isMeet) reportCall();
              else { clearInterval(callPoll); callPoll = 0; }
            }, 1000);
          };
          const md = navigator.mediaDevices;
          if (md && md.getUserMedia) {
            const gum = md.getUserMedia.bind(md);
            md.getUserMedia = (c) => gum(c).then((stream) => {
              stream.getTracks().forEach((t) => { tracks.add(t); t.addEventListener('ended', () => { tracks.delete(t); reportCall(); }); });
              ensureCallPoll();
              setTimeout(reportCall, 300);
              return stream;
            });
          }
          const micRe = /microphone/i, camRe = /camera/i;
          const meetButton = (re) => {
            for (const b of document.querySelectorAll('[data-is-muted]')) {
              if (re.test(b.getAttribute('aria-label') || '')) return b;
            }
            return null;
          };
          const live = (kind) => [...tracks].filter((t) => t.kind === kind && t.readyState === 'live');
          let callSent = '';
          const reportCall = () => {
            const mic = isMeet ? meetButton(micRe) : null, cam = isMeet ? meetButton(camRe) : null;
            const audio = live('audio'), video = live('video');
            let m = { call: false };
            if (mic || audio.length) {
              m = {
                call: true,
                mic: mic ? mic.getAttribute('data-is-muted') !== 'true' : audio.some((t) => t.enabled),
                cam: cam ? cam.getAttribute('data-is-muted') !== 'true' : video.some((t) => t.enabled),
                hasCam: !!cam || video.length > 0,
              };
            }
            const json = JSON.stringify(m);
            if (json !== callSent) { callSent = json; send(json); }
          };
          const toggleCapture = (kind) => {
            const button = isMeet ? meetButton(kind === 'audio' ? micRe : camRe) : null;
            if (button) { button.click(); }
            else {
              const list = live(kind);
              const on = list.some((t) => t.enabled);
              list.forEach((t) => { t.enabled = !on; });
            }
            setTimeout(reportCall, 250);
          };
          const callCommand = window.__embarkMedia;
          window.__embarkMedia = (cmd) => {
            if (cmd === 'mic') toggleCapture('audio');
            else if (cmd === 'cam') toggleCapture('video');
            else callCommand(cmd);
          };
          // Only poll calls on Google Meet or once getUserMedia has been used; idle tabs run zero timers.
          if (isMeet) ensureCallPoll();
          report();
        })();
        """
    }

    static func call(_ command: MediaCommand) -> String {
        "window.__embarkMedia && window.__embarkMedia(\(LoginScript.literal(command.rawValue)));"
    }
}
