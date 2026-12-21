(function () {
  if (window.__automasBranding) { return; }
  window.__automasBranding = true;

  function payload() {
    var el = document.getElementById('automas-branding');
    if (!el) { return null; }
    return {
      product: el.getAttribute('data-product') || 'Automas PBX',
      company: el.getAttribute('data-company') || 'Automas Technologies',
      about: el.getAttribute('data-about') || 'About Automas PBX',
      password: el.getAttribute('data-password') || 'Change Automas PBX Password',
      website: el.getAttribute('data-website') || 'Automas Technologies',
      dashboard: el.getAttribute('data-dashboard') || 'Automas PBX',
      login: el.getAttribute('data-login') || 'Sign in to Automas PBX'
    };
  }

  function branded(text, brand) {
    if (!text) { return text; }
    return text
      .replace(/About Issabel/g, brand.about)
      .replace(/Change Issabel Password/g, brand.password)
      .replace(/Issabel Website/g, brand.website)
      .replace(/Issabel Dashboard/g, brand.dashboard)
      .replace(/Welcome to Issabel/g, 'Welcome to ' + brand.product)
      .replace(/Issabel Admin/g, brand.product)
      .replace(/^Issabel$/, brand.product)
      .replace(/^Issabel\s+-\s+/, brand.product + ' - ')
      .replace(/^Issabel\s+\|\s+/, brand.product + ' | ');
  }

  function skipNode(node) {
    var el = node.parentElement;
    while (el) {
      if (el.id === 'automas-branding') { return true; }
      if (el.closest && (el.closest('footer.main') || el.closest('.login-bottom-links') || el.closest('script') || el.closest('style'))) {
        return true;
      }
      el = el.parentElement;
    }
    return false;
  }

  function walk(node, brand) {
    if (!node) { return; }
    if (node.nodeType === 3) {
      if (!skipNode(node)) {
        var next = branded(node.nodeValue, brand);
        if (next !== node.nodeValue) { node.nodeValue = next; }
      }
      return;
    }
    if (node.nodeType !== 1) { return; }
    if (node.closest && (node.closest('footer.main') || node.closest('.login-bottom-links') || node.tagName === 'SCRIPT' || node.tagName === 'STYLE')) {
      return;
    }
    var child = node.firstChild;
    while (child) {
      var current = child;
      child = child.nextSibling;
      walk(current, brand);
    }
  }

  function apply() {
    var brand = payload();
    if (!brand) { return; }
    if (document.title) {
      document.title = branded(document.title, brand);
    }
    walk(document.body, brand);
    brandDialogs(brand);
    var headings = document.querySelectorAll('h1, h2, h3, .dashboard-title, .box-title, .panel-title, legend');
    for (var i = 0; i < headings.length; i += 1) {
      var text = (headings[i].textContent || '').replace(/^\s+|\s+$/g, '');
      if (text === 'Issabel' || text === 'Issabel Dashboard' || text === 'Dashboard Issabel') {
        headings[i].textContent = brand.dashboard;
      }
    }
  }

  function brandDialogs(brand) {
    var title = document.querySelector('.neo-modal-issabel-popup-title');
    var content = document.querySelector('.neo-modal-issabel-popup-content');
    if (title && title.textContent) {
      title.textContent = branded(title.textContent.replace(/About Issabel/g, brand.about), brand);
    }
    if (content) {
      walk(content, brand);
    }
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', apply);
  } else {
    apply();
  }
  if (window.jQuery) {
    window.jQuery(document).ajaxComplete(function () {
      var brand = payload();
      if (brand) { brandDialogs(brand); }
    });
    window.jQuery(document).on('click', '#dialogaboutissabel, a.setadminpassword', function () {
      window.setTimeout(function () {
        var brand = payload();
        if (brand) { brandDialogs(brand); }
      }, 400);
    });
  }
})();
