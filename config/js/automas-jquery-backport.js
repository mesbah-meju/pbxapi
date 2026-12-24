/* BEGIN AUTOMAS JQUERY SECURITY BACKPORT 1 */
/* Appended by the Automas installer to legacy jQuery copies that Issabel and FreePBX still load.
   Backports upstream jQuery fixes without changing the public API used by existing modules. */
;(function (jq) {
  try {
    if (!jq || !jq.fn || jq.automasSecurityBackport) {
      return;
    }
    jq.automasSecurityBackport = 1;
    var parts = String(jq.fn.jquery || '0').split('.');
    var major = parseInt(parts[0], 10) || 0;
    var minor = parseInt(parts[1], 10) || 0;
    var olderThan = function (m, n) {
      return major < m || (major === m && minor < n);
    };
    var hasOwn = Object.prototype.hasOwnProperty;

    /* CVE-2015-9251: cross-domain responses are never executed as script (fixed upstream in 3.0.0). */
    if (olderThan(3, 0) && typeof jq.ajaxPrefilter === 'function') {
      jq.ajaxPrefilter(function (s) {
        if (s.crossDomain && s.contents) {
          s.contents.script = false;
        }
      });
    }

    /* CVE-2019-11358: deep extend ignores __proto__ keys (fixed upstream in 3.4.0). */
    if (olderThan(3, 4) && typeof jq.extend === 'function' && typeof jq.isPlainObject === 'function') {
      var isArray = typeof jq.isArray === 'function' ? jq.isArray : function (v) {
        return Object.prototype.toString.call(v) === '[object Array]';
      };
      var tainted = function (value, depth) {
        var key;
        if (depth > 32 || !value || typeof value !== 'object') {
          return false;
        }
        if (isArray(value)) {
          for (key = 0; key < value.length; key++) {
            if (tainted(value[key], depth + 1)) {
              return true;
            }
          }
          return false;
        }
        if (!jq.isPlainObject(value)) {
          return false;
        }
        for (key in value) {
          if (hasOwn.call(value, key)) {
            if (key === '__proto__' || tainted(value[key], depth + 1)) {
              return true;
            }
          }
        }
        return false;
      };
      var scrub = function (value, depth) {
        var out, key;
        if (depth > 32 || !value || typeof value !== 'object') {
          return value;
        }
        if (isArray(value)) {
          out = [];
          for (key = 0; key < value.length; key++) {
            out[key] = scrub(value[key], depth + 1);
          }
          return out;
        }
        if (!jq.isPlainObject(value)) {
          return value;
        }
        out = {};
        for (key in value) {
          if (hasOwn.call(value, key) && key !== '__proto__') {
            out[key] = scrub(value[key], depth + 1);
          }
        }
        return out;
      };
      var originalExtend = jq.extend;
      var safeExtend = function () {
        var args = Array.prototype.slice.call(arguments);
        var i;
        if (args[0] === true) {
          for (i = 2; i < args.length; i++) {
            if (tainted(args[i], 0)) {
              args[i] = scrub(args[i], 0);
            }
          }
        }
        return originalExtend.apply(this, args);
      };
      jq.extend = safeExtend;
      jq.fn.extend = safeExtend;
    }

    /* CVE-2020-11022 / CVE-2020-11023: markup containing raw-text or option elements is passed
       through unchanged, as in jQuery 3.5.0. Other markup keeps the legacy behaviour. */
    if (olderThan(3, 5) && typeof jq.htmlPrefilter === 'function') {
      var originalPrefilter = jq.htmlPrefilter;
      var risky = /<(?:style|option|select|optgroup|noscript|textarea|title|xmp|iframe|noembed|noframes|plaintext|template|script|svg|math)\b/i;
      jq.htmlPrefilter = function (html) {
        return risky.test(String(html)) ? html : originalPrefilter.call(this, html);
      };
    }
  } catch (automasBackportError) {
    /* Never break the page that loaded jQuery. */
  }
})(typeof window !== 'undefined' ? window.jQuery : undefined);
/* END AUTOMAS JQUERY SECURITY BACKPORT 1 */
