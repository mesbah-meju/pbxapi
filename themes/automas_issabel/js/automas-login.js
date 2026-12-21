(function () {
  if (window.__automasLoginToggle) {
    return;
  }
  window.__automasLoginToggle = 1;

  function ready(fn) {
    if (document.readyState === "loading") {
      document.addEventListener("DOMContentLoaded", fn);
    } else {
      fn();
    }
  }

  function eyeIcon(open) {
    if (open) {
      return '<svg viewBox="0 0 24 24" width="18" height="18" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2"><path d="M3 3l18 18"/><path d="M10.6 10.6A3 3 0 0 0 12 15a3 3 0 0 0 2.4-4.4"/><path d="M9.9 5.1A10.8 10.8 0 0 1 12 5c5 0 9.3 3.1 11 7-0.5 1.2-1.2 2.3-2.1 3.2"/><path d="M6.1 6.1C4.2 7.4 2.7 9.1 2 12c1.7 3.9 6 7 11 7 1.4 0 2.7-0.3 3.9-0.8"/></svg>';
    }
    return '<svg viewBox="0 0 24 24" width="18" height="18" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2"><path d="M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7S2 12 2 12z"/><circle cx="12" cy="12" r="3"/></svg>';
  }

  function setVisible(input, btn, show) {
    input.type = show ? "text" : "password";
    btn.setAttribute("aria-pressed", show ? "true" : "false");
    btn.setAttribute("aria-label", show ? "Hide password" : "Show password");
    btn.innerHTML = eyeIcon(show);
  }

  function bind(input, btn) {
    if (!btn || btn.getAttribute("data-automas-bound") === "1") {
      return;
    }
    btn.setAttribute("data-automas-bound", "1");
    btn.type = "button";
    setVisible(input, btn, false);
    btn.addEventListener("click", function (event) {
      event.preventDefault();
      event.stopPropagation();
      setVisible(input, btn, input.type === "password");
      input.focus();
    });
  }

  function enhance(input) {
    if (!input || input.getAttribute("data-automas-pass") === "1") {
      return;
    }
    input.setAttribute("data-automas-pass", "1");
    input.type = "password";

    var group = input.closest ? input.closest(".input-group") : null;
    var wrap = group || input.parentNode;
    if (group) {
      group.classList.add("automas-pass-group");
    } else if (!wrap.classList || !wrap.classList.contains("automas-pass-wrap")) {
      var holder = document.createElement("div");
      holder.className = "automas-pass-wrap";
      wrap.insertBefore(holder, input);
      holder.appendChild(input);
      wrap = holder;
    }

    wrap.style.position = wrap.style.position || "relative";
    input.style.paddingRight = "44px";

    var btn = wrap.querySelector(".automas-pass-toggle");
    if (!btn) {
      btn = document.createElement("button");
      btn.className = "automas-pass-toggle";
      wrap.appendChild(btn);
    }
    btn.style.position = "absolute";
    btn.style.top = "0";
    btn.style.right = "0";
    btn.style.bottom = "0";
    btn.style.width = "44px";
    btn.style.height = "auto";
    btn.style.border = "0";
    btn.style.background = "transparent";
    btn.style.cursor = "pointer";
    btn.style.color = "#1b3f6b";
    btn.style.zIndex = "3";
    bind(input, btn);
  }

  ready(function () {
    if (!document.body) {
      return;
    }
    if (!document.body.classList.contains("login-page") && !document.body.classList.contains("login-screen")) {
      return;
    }
    enhance(document.querySelector('input[name="input_pass"]'));
  });
})();
