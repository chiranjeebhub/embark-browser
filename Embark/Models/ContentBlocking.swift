import Foundation

/// Blocking ads and trackers: where the list comes from and the rules for using it. The
/// Chromium engine does the blocking itself (CEFBridge), on the network thread.
///
/// The list is HaGeZi's Multi NORMAL (github.com/hagezi/dns-blocklists, GPL-3.0), which also
/// covers phishing, malware and scam domains and is built not to break sites. It's downloaded
/// at runtime and kept up to date, not shipped with Embark.
enum ContentBlocking {
    static let listURLs = [
        URL(string: "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/multi-onlydomains.txt")!,
        URL(string: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/multi-onlydomains.txt")!,
    ]

    /// How old the saved list may get before Embark fetches a new one.
    static let refreshInterval: TimeInterval = 3 * 24 * 60 * 60

    /// Whether downloaded text looks like a usable list (not an error page or a cut-off file).
    static func isValidList(_ text: String) -> Bool {
        var domains = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let entry = line.trimmingCharacters(in: .whitespaces)
            if entry.isEmpty || entry.hasPrefix("#") { continue }
            if entry.contains(" ") || entry.contains("<") || !entry.contains(".") { return false }
            domains += 1
        }
        return domains >= 1000
    }

    /// The site a host belongs to: "news.bbc.co.uk" -> "bbc.co.uk". The same heuristic as
    /// CEFBridge's, which decides what counts as the page's own site.
    static func site(of host: String) -> String {
        let labels = host.lowercased().split(separator: ".").map(String.init)
        guard labels.count > 2 else { return host.lowercased() }
        let keep = labels[labels.count - 1].count == 2 && labels[labels.count - 2].count <= 3 ? 3 : 2
        return labels.suffix(keep).joined(separator: ".")
    }

    /// What a per-site exception is saved as: the host without "www.". It covers that host
    /// and its subdomains, never sibling sites ("foo.github.io" doesn't cover "bar.github.io").
    static func exceptionKey(for host: String) -> String {
        let host = host.lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Whether `host` falls under one of the exceptions.
    static func isAllowed(_ host: String, in exceptions: Set<String>) -> Bool {
        var rest = Substring(host.lowercased())
        while !rest.isEmpty {
            if exceptions.contains(String(rest)) { return true }
            guard let dot = rest.firstIndex(of: ".") else { break }
            rest = rest[rest.index(after: dot)...]
        }
        return false
    }

    /// Whether a page on `pageHost` making a request to `host` has it blocked, given the list
    /// and the sites the user turned blocking off for. Mirrors CEFBridge's IsBlocked.
    static func blocks(_ host: String, from pageHost: String?, list: Set<String>, allowedSites: Set<String>) -> Bool {
        let host = host.lowercased()
        if let pageHost {
            if site(of: host) == site(of: pageHost) || isAllowed(pageHost, in: allowedSites) { return false }
        }
        var rest = Substring(host)
        while !rest.isEmpty {
            if list.contains(String(rest)) { return true }
            guard let dot = rest.firstIndex(of: ".") else { break }
            rest = rest[rest.index(after: dot)...]
        }
        return false
    }
}

extension ContentBlocking {
    /// Runs in pages where blocking is on: collapses ad slots left empty because their ad was
    /// blocked, so pages don't show grey boxes and gaps where ads would have been. A slot is an
    /// element whose id or class names it as an ad (whole words, so "header" or "thread" never
    /// match) or that ad networks mark (GPT, AdSense); it's hidden only while it shows nothing
    /// but empty frames, placeholders and "Advertisement" labels.
    static let hideEmptyAdSlotsScript = #"""
    (() => {
      if (window.__embarkAdSlots) return;
      window.__embarkAdSlots = true;
      const word = /(^|[\s_-])(ad|ads|advertisement|adslot|adunit|adbox|adwrap|adwrapper|adcontainer|ad-slot|ad-unit|ad-container|ad-wrapper|ad-feedback|dfp|gpt|banner-ad|sponsored-ad)(?=$|[\s_-])/i;
      const marked = '[id^="google_ads_iframe"],[id^="div-gpt-ad"],ins.adsbygoogle,[data-google-query-id],[data-ad-slot],[data-ad-unit],[data-ad],[data-adunit],[aria-label="Advertisement" i],[aria-label="Ads" i]';
      const label = /^\s*(advertisement|advertisements|ad|ads|sponsored|anzeige|publicité|publicidad|feedback|ad feedback|scroll to continue( with content)?|story continues below( this ad)?)\s*$/i;
      const hidden = new WeakSet();
      // Known ad slot candidates found so far, so settle checks don't re-scan the whole DOM 4 more times.
      const tracked = new Set();

      const hasAdName = (el) => {
        const name = (el.id || '') + ' ' + (typeof el.className === 'string' ? el.className : '');
        return name.length > 1 && word.test(name);
      };

      const isSlot = (el) => el.matches?.(marked) || hasAdName(el);

      // Nothing worth showing: no real image, video, canvas or text beyond an ad label.
      const isEmpty = (el) => {
        if (el === document.body || el === document.documentElement) return false;
        if (el.childElementCount > 0) {
          if (el.querySelector('video, canvas, embed, object, input, textarea, select, button')) return false;
          for (const img of el.querySelectorAll('img, picture, svg')) {
            const r = img.getBoundingClientRect();
            if (r.width > 2 && r.height > 2) return false;
          }
        }
        // Check textContent first (no layout cost); only read layout-forcing innerText when needed.
        const rawText = (el.textContent || '').trim();
        if (rawText) {
          const text = (el.innerText || '').trim();
          if (text && !text.split('\n').every((line) => !line.trim() || label.test(line))) return false;
        }
        // Frames of blocked ads are empty; a frame from the page's own site might not be.
        if (el.childElementCount > 0) {
          for (const frame of el.querySelectorAll('iframe')) {
            try {
              const doc = frame.contentDocument;
              if (doc && doc.body && (doc.body.innerText.trim() || doc.body.querySelector('img, video'))) return false;
            } catch (e) { /* another site's frame: its ad request was answered empty */ }
          }
        }
        return true;
      };

      // Only what takes up room on screen: skips scripts, anchors, inputs and empty lists.
      const takesSpace = (el) => {
        const r = el.getBoundingClientRect();
        return r.width > 0 && r.height > 0;
      };

      const hide = (el) => {
        el.style.setProperty('display', 'none', 'important');
        hidden.add(el);
        tracked.delete(el);
      };

      // A bare block next to a slot that only holds the slot's space open (Wired's spacer).
      const isSpacer = (el) => el && !hidden.has(el) && el.children.length === 0 && !el.textContent.trim() &&
        !/^(IMG|VIDEO|CANVAS|IFRAME|INPUT|TEXTAREA|SELECT|BUTTON|HR|BR|SVG)$/i.test(el.tagName) && el.getBoundingClientRect().height > 20;

      // Slots in or around `roots`: the elements themselves, everything inside them, and the
      // few elements above them (an ad's frame is often added into a slot that's already there).
      const slotsIn = (roots) => {
        const candidates = new Set();
        for (const root of roots) {
          if (!root.isConnected) continue;
          if (root === document.documentElement) {
            for (const el of document.querySelectorAll(marked)) { if (!hidden.has(el)) candidates.add(el); }
            for (const el of document.querySelectorAll('[id], [class]')) {
              if (!hidden.has(el) && !candidates.has(el) && hasAdName(el)) candidates.add(el);
            }
            continue;
          }
          for (let el = root, depth = 0; el && el !== document.body && depth < 6; el = el.parentElement, depth++) {
            if (!hidden.has(el) && isSlot(el)) candidates.add(el);
          }
          for (const el of root.querySelectorAll(marked)) { if (!hidden.has(el)) candidates.add(el); }
          for (const el of root.querySelectorAll('[id], [class]')) {
            if (!hidden.has(el) && !candidates.has(el) && hasAdName(el)) candidates.add(el);
          }
        }
        return candidates;
      };

      const sweepCandidates = (candidates) => {
        // Pure read pass first, then write pass, eliminating per-slot layout thrashing.
        const toHide = [];
        for (let el of candidates) {
          if (hidden.has(el) || !el.isConnected) { tracked.delete(el); continue; }
          tracked.add(el);
          if (!takesSpace(el) || !isEmpty(el)) continue;
          // Take a wrapper whose only content is this slot along with it, so its margins go too.
          while (el.parentElement && el.parentElement !== document.body && el.parentElement.children.length === 1 &&
                 isEmpty(el.parentElement)) el = el.parentElement;
          const before = el.previousElementSibling, after = el.nextElementSibling;
          toHide.push(el);
          if (isSpacer(before)) toHide.push(before);
          if (isSpacer(after)) toHide.push(after);
        }
        for (const el of toHide) { if (!hidden.has(el)) hide(el); }
      };

      const sweep = (roots = [document.documentElement]) => {
        sweepCandidates(slotsIn(roots));
      };

      const idle = window.requestIdleCallback ? (f) => requestIdleCallback(f, { timeout: 500 }) : (f) => setTimeout(f, 0);

      // Pages add elements all the time (feeds, chat, timers). Only what was added since the
      // last sweep is looked at, so a busy page doesn't get its whole DOM rescanned and laid
      // out several times a second.
      let added = new Set(), queued = false;
      const schedule = (records) => {
        for (const record of records) {
          for (const node of record.addedNodes) {
            // A text node: its parent changed.
            const el = node.nodeType === 1 ? node : record.target;
            if (el && el.nodeType === 1) added.add(el);
          }
          // Content taken out can leave its slot empty.
          if (record.removedNodes.length && record.target.nodeType === 1) added.add(record.target);
        }
        if (queued || added.size === 0) return;
        queued = true;
        setTimeout(() => {
          queued = false;
          // Lots of new content at once (a page rendering itself): one full sweep is cheaper.
          const roots = added.size > 300 ? [document.documentElement] : [...added];
          added = new Set();
          sweep(roots);
        }, 300);
      };
      sweep();
      new MutationObserver(schedule).observe(document.documentElement, { childList: true, subtree: true });
      // Ad slots often fill in or get their size late; re-check known slots during idle slices
      // without re-scanning every element in the document.
      [1000, 3000, 6000, 12000].forEach((t) => setTimeout(() => {
        if (tracked.size > 0) idle(() => sweepCandidates([...tracked]));
      }, t));
    })();
    """#
}
