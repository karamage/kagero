/*
 * Kagero 陽炎 — Interactive Plate Inspector & Spectral Wavelength Bench
 * Uses the exact hero-wavelength sampling and CIE 1931 multi-lobe observer fit
 * from Sources/Kagero/Shaders/02_Spectrum.metal.
 */
(function () {
  "use strict";

  const isJa = document.documentElement.lang === "ja";

  /* ---- 1. Copy-to-clipboard buttons ---- */
  function attachCopy(btn, getText) {
    if (!btn) return;
    const orig = btn.textContent;
    btn.addEventListener("click", async () => {
      const text = typeof getText === "function" ? getText() : btn.dataset.copy || "";
      if (!text) return;
      try {
        await navigator.clipboard.writeText(text);
        btn.textContent = isJa ? "コピー済み" : "Copied";
        btn.classList.add("copied");
        window.setTimeout(() => {
          btn.textContent = orig;
          btn.classList.remove("copied");
        }, 1600);
      } catch (_) {
        btn.textContent = isJa ? "選択してコピー" : "Select text";
      }
    });
  }

  document.querySelectorAll("[data-copy]").forEach((btn) => {
    attachCopy(btn, () => btn.dataset.copy);
  });

  /* ---- 2. Hero contact-sheet plate switcher ---- */
  const heroImg = document.getElementById("hero-plate-img");
  const heroCode = document.getElementById("hero-plate-code");
  const heroCaption = document.getElementById("hero-plate-caption");
  const heroSpec = document.getElementById("hero-plate-spec");
  const stripButtons = Array.from(document.querySelectorAll(".strip-item"));

  if (heroImg && stripButtons.length) {
    stripButtons.forEach((btn) => {
      btn.addEventListener("click", () => {
        stripButtons.forEach((b) => b.setAttribute("aria-pressed", "false"));
        btn.setAttribute("aria-pressed", "true");
        heroImg.src = btn.dataset.src;
        heroImg.alt = btn.dataset.alt;
        heroImg.dataset.scene = btn.dataset.scene;
        if (heroCode) heroCode.textContent = btn.dataset.code;
        if (heroCaption) heroCaption.textContent = btn.dataset.caption;
        if (heroSpec) heroSpec.textContent = btn.dataset.spec;
      });
    });

    heroImg.addEventListener("click", () => {
      const targetScene = heroImg.dataset.scene || "river";
      const match = document.querySelector(`.plate-trigger[data-scene="${targetScene}"]`);
      if (match) match.click();
    });
  }

  /* ---- 3. Contact-sheet category filter ---- */
  const filterTabs = Array.from(document.querySelectorAll(".filter-tab"));
  const plateCards = Array.from(document.querySelectorAll(".plate-card"));

  if (filterTabs.length && plateCards.length) {
    filterTabs.forEach((tab) => {
      tab.addEventListener("click", () => {
        const filter = tab.dataset.filter;
        filterTabs.forEach((t) => t.setAttribute("aria-pressed", "false"));
        tab.setAttribute("aria-pressed", "true");
        plateCards.forEach((card) => {
          const tags = (card.dataset.tags || "").split(" ");
          const show = filter === "all" || tags.includes(filter);
          card.classList.toggle("is-hidden", !show);
        });
      });
    });
  }

  /* ---- 4. Darkroom Plate Lightbox Dialog ---- */
  const dialog = document.getElementById("plate-dialog");
  const triggers = Array.from(document.querySelectorAll(".plate-trigger"));

  if (dialog && triggers.length) {
    const dlgImg = document.getElementById("dialog-img");
    const dlgTitle = document.getElementById("dialog-title");
    const dlgSpec = document.getElementById("dialog-spec");
    const dlgDesc = document.getElementById("dialog-desc");
    const dlgCmd = document.getElementById("dialog-cmd-text");
    const dlgCopy = document.getElementById("dialog-copy-btn");
    const dlgPrev = document.getElementById("dialog-prev");
    const dlgNext = document.getElementById("dialog-next");
    const dlgClose = document.getElementById("dialog-close");

    let currentIdx = 0;

    function getVisibleTriggers() {
      return triggers.filter((el) => !el.closest(".plate-card")?.classList.contains("is-hidden"));
    }

    function showPlate(idx) {
      const visible = getVisibleTriggers();
      if (!visible.length) return;
      currentIdx = ((idx % visible.length) + visible.length) % visible.length;
      const el = visible[currentIdx];
      const scene = el.dataset.scene;
      dlgImg.src = el.dataset.src;
      dlgImg.alt = el.dataset.alt;
      dlgTitle.textContent = `${el.dataset.num} — ${scene}`;
      dlgSpec.textContent = el.dataset.spec;
      dlgDesc.textContent = el.dataset.desc;
      const cmd = `swift run -c release kagero render ${scene} -d`;
      dlgCmd.textContent = cmd;
      dlgCopy.dataset.copy = cmd;
    }

    triggers.forEach((el) => {
      el.addEventListener("click", () => {
        const visible = getVisibleTriggers();
        const idx = Math.max(0, visible.indexOf(el));
        showPlate(idx);
        dialog.showModal();
      });
    });

    if (dlgPrev) dlgPrev.addEventListener("click", () => showPlate(currentIdx - 1));
    if (dlgNext) dlgNext.addEventListener("click", () => showPlate(currentIdx + 1));
    if (dlgClose) dlgClose.addEventListener("click", () => dialog.close());
    attachCopy(dlgCopy, () => dlgCopy.dataset.copy);

    dialog.addEventListener("click", (e) => {
      if (e.target === dialog) dialog.close();
    });

    dialog.addEventListener("keydown", (e) => {
      if (e.key === "ArrowLeft") {
        e.preventDefault();
        showPlate(currentIdx - 1);
      } else if (e.key === "ArrowRight") {
        e.preventDefault();
        showPlate(currentIdx + 1);
      }
    });
  }

  /* ---- 5. Interactive Hero-Wavelength Optical Bench (02_Spectrum.metal) ---- */
  const slider = document.getElementById("sobol-u");
  const uDisplay = document.getElementById("sobol-u-val");
  const mediumBtns = Array.from(document.querySelectorAll(".medium-btn"));
  const markers = Array.from(document.querySelectorAll(".spectrum-marker"));
  const cells = Array.from(document.querySelectorAll(".wl-cell"));

  if (slider && markers.length === 4 && cells.length === 4) {
    const K_MIN = 360.0;
    const K_MAX = 830.0;

    // Exact Fraunhofer wavelengths (nm) for Cauchy dispersion fit from (n_d, V_d)
    const L_D = 587.56;
    const L_F = 486.13;
    const L_C = 656.27;

    const MEDIA = {
      diamond: { ior: 2.4175, abbe: 55.3 },
      flint: { ior: 1.62, abbe: 30.0 },
      bk7: { ior: 1.5168, abbe: 64.2 }
    };

    let activeMedium = "diamond";

    function asymGauss(x, mu, s1, s2) {
      const t = (x - mu) / (x < mu ? s1 : s2);
      return Math.exp(-0.5 * t * t);
    }

    // Wyman, Sloan & Shirley 2013 fit from 02_Spectrum.metal
    function wavelengthToCssRgb(l) {
      const X =
        1.056 * asymGauss(l, 599.8, 37.9, 31.0) +
        0.362 * asymGauss(l, 442.0, 16.0, 26.7) -
        0.065 * asymGauss(l, 501.1, 20.4, 26.2);
      const Y =
        0.821 * asymGauss(l, 568.8, 46.9, 40.5) +
        0.286 * asymGauss(l, 530.9, 16.3, 31.1);
      const Z =
        1.217 * asymGauss(l, 437.0, 11.8, 36.0) +
        0.681 * asymGauss(l, 459.0, 26.0, 13.8);

      let r = 3.2406 * X - 1.5372 * Y - 0.4986 * Z;
      let g = -0.9689 * X + 1.8758 * Y + 0.0415 * Z;
      let b = 0.0557 * X - 0.2040 * Y + 1.0570 * Z;

      r = Math.max(0, r);
      g = Math.max(0, g);
      b = Math.max(0, b);
      const m = Math.max(r, g, b, 1e-4);
      const srgb = (c) => {
        const v = Math.min(1, c / m);
        return Math.round(255 * (v <= 0.0031308 ? 12.92 * v : 1.055 * Math.pow(v, 1 / 2.4) - 0.055));
      };
      // Gently attenuate near-UV / near-IR edges
      const vis = l < 410 ? Math.max(0.25, (l - 360) / 50) : l > 700 ? Math.max(0.2, (830 - l) / 130) : 1;
      return `rgb(${Math.round(srgb(r) * vis)}, ${Math.round(srgb(g) * vis)}, ${Math.round(srgb(b) * vis)})`;
    }

    // Exact sampleWavelengths(u) from 02_Spectrum.metal
    function sampleWavelengths(u) {
      return [0, 0.25, 0.5, 0.75].map((off) => {
        const v = (u + off) % 1;
        const lRaw = 538.0 - 138.888889 * Math.atanh(0.85691062 - 1.82750197 * v);
        const l = Math.min(K_MAX, Math.max(K_MIN, lRaw));
        const c = Math.cosh(0.0072 * (l - 538.0));
        const pdf = 0.0039398042 / (c * c);
        return { l, pdf };
      });
    }

    // Cauchy n(lambda) = A + B / lambda^2 matched to (n_d, V_d)
    function cauchyIOR(lambdaNm, nd, vd) {
      const invF2 = 1 / (L_F * L_F);
      const invC2 = 1 / (L_C * L_C);
      const invD2 = 1 / (L_D * L_D);
      const B = (nd - 1) / (vd * (invF2 - invC2));
      const A = nd - B * invD2;
      return A + B / (lambdaNm * lambdaNm);
    }

    function updateBench() {
      const u = parseFloat(slider.value);
      if (uDisplay) uDisplay.textContent = u.toFixed(2);
      const med = MEDIA[activeMedium] || MEDIA.diamond;
      const samples = sampleWavelengths(u);

      samples.forEach((s, i) => {
        const pct = ((s.l - K_MIN) / (K_MAX - K_MIN)) * 100;
        const color = wavelengthToCssRgb(s.l);
        const ior = cauchyIOR(s.l, med.ior, med.abbe);

        markers[i].style.left = `${pct.toFixed(2)}%`;

        const swatch = cells[i].querySelector(".wl-swatch");
        const nmEl = cells[i].querySelector(".wl-nm");
        const iorEl = cells[i].querySelector(".wl-ior");
        if (swatch) swatch.style.backgroundColor = color;
        if (nmEl) nmEl.textContent = `${s.l.toFixed(1)} nm`;
        if (iorEl) {
          const role = i === 0 ? (isJa ? "主波長 · 屈折" : "hero · refracts") : `p=${(s.pdf * 100).toFixed(2)}%/nm`;
          iorEl.textContent = `n = ${ior.toFixed(4)} · ${role}`;
        }
      });
    }

    slider.addEventListener("input", updateBench);
    mediumBtns.forEach((btn) => {
      btn.addEventListener("click", () => {
        mediumBtns.forEach((b) => b.setAttribute("aria-pressed", "false"));
        btn.setAttribute("aria-pressed", "true");
        activeMedium = btn.dataset.medium;
        updateBench();
      });
    });

    updateBench();
  }
})();
