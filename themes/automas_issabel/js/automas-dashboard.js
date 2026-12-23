(function () {
  if (window.__automasDashboardGuard) { return; }
  window.__automasDashboardGuard = true;

  function flags() {
    var el = document.getElementById('automas-branding');
    var unusedLicense = true;
    var unusedMonitor = true;
    if (el) {
      unusedLicense = el.getAttribute('data-license-unused') !== '0';
      unusedMonitor = el.getAttribute('data-monitor-unused') !== '0';
    }
    return { unusedLicense: unusedLicense, unusedMonitor: unusedMonitor };
  }

  function textOf(node) {
    return ((node && (node.innerText || node.textContent)) || '').replace(/\s+/g, ' ').trim();
  }

  function isSecurityAlert(text) {
    return /security|integrity|unauthorized|failed login|authentication|compromise|webshell|intrusion|certificate|expired password|disk (full|space)|asterisk (stopped|down)|service (stopped|down)/i.test(text);
  }

  function isGplAttribution(text) {
    return /licensed under the gpl|gnu general public license|opensource\.org\/licenses\/gpl/i.test(text);
  }

  function isPromo(text, href) {
    var blob = (text + ' ' + (href || '')).toLowerCase();
    if (isGplAttribution(blob) || isSecurityAlert(blob)) { return false; }
    return /patreon\.com|bounty\.issabel\.org|issabel\.guru|buy( now)?|subscribe|donate to issabel|support issabel|promotional|special offer/.test(blob);
  }

  function isRegistration(text, href) {
    var blob = (text + ' ' + (href || '')).toLowerCase();
    if (isSecurityAlert(blob) || isGplAttribution(blob)) { return false; }
    return /register (your )?(pbx|issabel|server)|issabel registration|cloud.?register|registration required|not registered|modules\/registration|menu=registration/.test(blob);
  }

  function isUnusedLicenseNotice(text) {
    if (!flags().unusedLicense) { return false; }
    if (isSecurityAlert(text) || isGplAttribution(text)) { return false; }
    return /issabel network|no license found|network license|license not found|unlicensed network/i.test(text);
  }

  function isUnusedMonitorNotice(text) {
    if (!flags().unusedMonitor) { return false; }
    if (isSecurityAlert(text)) { return false; }
    return /issabel monitor|monitor license|monitoring (module|service) (is )?(not installed|unused|unavailable)|no monitor(ing)? (license|service)/i.test(text);
  }

  function shouldHide(node) {
    if (!node || node.nodeType !== 1) { return false; }
    if (node.closest && (node.closest('footer') || node.closest('.login-bottom-links') || node.closest('.login-meta') || node.closest('#message_error') || node.closest('.div_msg_errors'))) {
      return false;
    }
    var href = '';
    if (node.tagName === 'A') { href = node.getAttribute('href') || ''; }
    var link = node.querySelector && node.querySelector('a[href]');
    if (!href && link) { href = link.getAttribute('href') || ''; }
    var text = textOf(node);
    if (!text && !href) { return false; }
    return isPromo(text, href) || isRegistration(text, href) || isUnusedLicenseNotice(text) || isUnusedMonitorNotice(text);
  }

  function hideNode(node) {
    if (!node || node.getAttribute('data-automas-hidden') === '1') { return; }
    node.setAttribute('data-automas-hidden', '1');
    node.style.setProperty('display', 'none', 'important');
  }

  function closeDialog(node) {
    var dialog = node.closest && (node.closest('.ui-dialog') || node.closest('.modal') || node.closest('.neo-modal-issabel-popup') || node.closest('[role="dialog"]'));
    if (!dialog) { return; }
    var closer = dialog.querySelector('.ui-dialog-titlebar-close, .close, [data-dismiss="modal"], .neo-modal-close');
    if (closer && closer.click) {
      closer.click();
    } else {
      hideNode(dialog);
    }
  }

  function scan(root) {
    var scope = root || document;
    var nodes = scope.querySelectorAll ? scope.querySelectorAll('div, section, aside, article, p, li, a, span, iframe, .ui-dialog, .modal, .neo-modal, .issabel-notification, .alert, .banner') : [];
    var i;
    for (i = 0; i < nodes.length; i += 1) {
      if (!shouldHide(nodes[i])) { continue; }
      hideNode(nodes[i]);
      closeDialog(nodes[i]);
    }
  }

  function blockPopup(original) {
    return function (url) {
      var target = String(url || '');
      if (/registration|patreon\.com|issabel\.guru|bounty\.issabel\.org/i.test(target)) {
        return null;
      }
      return original.apply(window, arguments);
    };
  }

  if (window.open) {
    window.open = blockPopup(window.open.bind(window));
  }

  function apply() {
    scan(document);
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', apply);
  } else {
    apply();
  }
  if (window.MutationObserver) {
    new MutationObserver(function () { apply(); }).observe(document.documentElement, { childList: true, subtree: true });
  }
  if (window.jQuery) {
    window.jQuery(document).ajaxComplete(function () { apply(); });
  }
})();
