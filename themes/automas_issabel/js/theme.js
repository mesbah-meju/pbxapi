(function ($) {
  if (!$) { return; }

  function closeDropdowns() {
    $('.dropdown.open').removeClass('open');
  }

  $(document).on('click', '[data-toggle="dropdown"]', function (e) {
    e.preventDefault();
    e.stopPropagation();
    var $parent = $(this).closest('.dropdown');
    var open = $parent.hasClass('open');
    closeDropdowns();
    if (!open) { $parent.addClass('open'); }
  });

  $(document).on('click', function () { closeDropdowns(); });
  $(document).on('click', '.dropdown-menu', function (e) { e.stopPropagation(); });

  $(document).on('click', '[data-toggle="collapse"]', function (e) {
    e.preventDefault();
    var target = $(this).attr('href') || $(this).data('target');
    if (!target) { return; }
    var $panel = $(target);
    var parent = $(this).data('parent');
    if (parent) {
      $(parent).find('.panel-collapse.in').not($panel).removeClass('in');
    }
    $panel.toggleClass('in');
  });

  $(document).on('click', '[data-dismiss="modal"]', function () {
    $(this).closest('.modal').removeClass('in').hide();
    $('.modal-backdrop').remove();
  });

  $(document).on('click', '.sidebar-collapse-icon, .sidebar-mobile-toggle, .header-menu-toggle, .sidebar-mobile-menu a', function (e) {
    e.preventDefault();
    $('body').toggleClass('sidebar-collapsed');
    $('.sidebar-menu').toggleClass('open');
  });

  $(document).on('click', '#main-menu > li > a', function () {
    var $li = $(this).parent();
    if ($li.children('ul').length) {
      $li.toggleClass('opened');
    }
  });

  $(document).on('click', '#togglestickynote1', function (e) {
    e.preventDefault();
    $('#neo-sticky-note').toggle();
  });

  window.toggle_sidebar_menu = window.toggle_sidebar_menu || function () {
    $('.page-container').toggleClass('sidebar-collapsed');
  };

  window.hide_message_error = window.hide_message_error || function () {
    $('#message_error').hide();
  };

  if ($('#input_user').length) {
    $('#input_user').trigger('focus');
  }

  if (document.body && (document.body.classList.contains('login-page') || document.body.classList.contains('login-screen')) && !window.__automasLoginToggle && !document.querySelector('script[data-automas-login]')) {
    var loginScript = document.createElement('script');
    loginScript.src = (document.querySelector('script[src*="js/theme.js"]') || {}).src;
    loginScript.src = loginScript.src ? loginScript.src.replace(/js\/theme\.js.*$/, 'js/automas-login.js') : 'js/automas-login.js';
    loginScript.setAttribute('data-automas-login', '1');
    document.body.appendChild(loginScript);
  }
})(window.jQuery);
