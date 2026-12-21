{include file="_common/_branding.tpl"}
<!DOCTYPE html>
<html lang="{$LANG|default:'en'|escape}">
<head>
    <meta charset="utf-8">
    <meta http-equiv="X-UA-Compatible" content="IE=edge">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <meta name="referrer" content="same-origin">
    <title>{$AUTOMAS_PRODUCT_NAME|escape} — {$PAGE_NAME|escape}</title>
    <link rel="icon" href="{$WEBPATH}themes/{$THEMENAME}/{$AUTOMAS_FAVICON|escape}" type="image/x-icon">
    <link rel="shortcut icon" href="{$WEBPATH}themes/{$THEMENAME}/{$AUTOMAS_FAVICON|escape}">
    <link rel="stylesheet" href="{$WEBPATH}themes/{$THEMENAME}/css/branding.css">
    <link rel="stylesheet" href="{$WEBPATH}themes/{$THEMENAME}/css/icons.css">
    <link rel="stylesheet" href="{$WEBPATH}themes/{$THEMENAME}/css/theme.css">
    {$HEADER_LIBS_JQUERY}
</head>
<body class="login-screen">
<div class="login-stage">
    <header class="login-topbar">
        <div class="login-logo-plate">
            <img src="{$WEBPATH}themes/{$THEMENAME}/{$AUTOMAS_LOGO_LOGIN|escape}" alt="{$AUTOMAS_COMPANY_NAME|escape}">
        </div>
        <div class="login-topbar-copy">
            <strong>{$AUTOMAS_PRODUCT_NAME|escape}</strong>
            <span>{$AUTOMAS_COMPANY_NAME|escape}</span>
        </div>
    </header>
    <main class="login-panel">
        <p class="login-kicker">Administration console</p>
        <h1>Sign in</h1>
        <p class="login-lead">{$AUTOMAS_LOGIN_TEXT|escape}</p>
        {if !empty($LOGIN_INCORRECT)}
            <div class="form-login-error" role="alert">{$LOGIN_INCORRECT|escape}</div>
        {/if}
        <form method="post" class="login-form" autocomplete="on">
            <label class="field-label" for="input_user">{$USERNAME|escape}</label>
            <input type="text" class="form-control" name="input_user" id="input_user" placeholder="{$USERNAME|escape}" autocomplete="username" required>
            <label class="field-label" for="input_pass">{$PASSWORD|escape}</label>
            <div class="automas-pass-wrap">
                <input type="password" class="form-control" name="input_pass" id="input_pass" placeholder="{$PASSWORD|escape}" autocomplete="current-password" required>
                <button type="button" class="automas-pass-toggle" aria-label="Show password" aria-pressed="false">
                    <svg viewBox="0 0 24 24" width="18" height="18" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2"><path d="M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7S2 12 2 12z"/><circle cx="12" cy="12" r="3"/></svg>
                </button>
            </div>
            <button type="submit" class="btn btn-primary btn-login" name="submit_login">{$SUBMIT|escape}</button>
        </form>
    </main>
    <footer class="login-meta">
        <a href="{$AUTOMAS_WEBSITE|escape}" rel="noopener noreferrer" target="_blank">{$AUTOMAS_COMPANY_NAME|escape}</a>
        <span>© {$AUTOMAS_COPYRIGHT_YEAR|escape}</span>
        <span>{$AUTOMAS_COMPANY_NAME|escape} · <a href="http://www.issabel.org" rel="noopener noreferrer" target="_blank">Issabel</a> {$ISSABEL_LICENSED} <a href="http://www.opensource.org/licenses/gpl-license.php" rel="noopener noreferrer" target="_blank">GPL</a>. 2006 - {$currentyear}.</span>
    </footer>
</div>
<div id="automas-branding" hidden data-product="{$AUTOMAS_PRODUCT_NAME|escape}" data-company="{$AUTOMAS_COMPANY_NAME|escape}" data-about="{$AUTOMAS_ABOUT_LABEL|escape}" data-password="{$AUTOMAS_PASSWORD_LABEL|escape}" data-website="{$AUTOMAS_WEBSITE_LABEL|escape}" data-dashboard="{$AUTOMAS_DASHBOARD_HEADING|escape}" data-login="{$AUTOMAS_LOGIN_TEXT|escape}"></div>
<script src="{$WEBPATH}themes/{$THEMENAME}/js/theme.js"></script>
<script src="{$WEBPATH}themes/{$THEMENAME}/js/automas-branding.js"></script>
</body>
</html>
