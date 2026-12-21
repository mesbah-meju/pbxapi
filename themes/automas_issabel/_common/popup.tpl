{assign var="AUTOMAS_COMPANY_NAME" value="Automas Technologies"}
{assign var="AUTOMAS_PRODUCT_NAME" value="Automas PBX"}
{assign var="AUTOMAS_WEBSITE" value="https://www.automas.com.bd/"}
{assign var="AUTOMAS_LOGIN_TEXT" value="Sign in to Automas PBX"}
{assign var="AUTOMAS_ABOUT_LABEL" value="About Automas PBX"}
{assign var="AUTOMAS_PASSWORD_LABEL" value="Change Automas PBX Password"}
{assign var="AUTOMAS_WEBSITE_LABEL" value="Automas Technologies"}
{assign var="AUTOMAS_DASHBOARD_HEADING" value="Automas PBX"}
{assign var="AUTOMAS_LOGO_LOGIN" value="images/issabel_logo_mini.png"}
{assign var="AUTOMAS_LOGO_SIDEBAR" value="images/issabel_logo_mini2.png"}
{assign var="AUTOMAS_FAVICON" value="favicon.ico"}
{assign var="AUTOMAS_COPYRIGHT_YEAR" value="2026"}
<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>{$AUTOMAS_PRODUCT_NAME|escape}</title>
    <link rel="shortcut icon" href="{$WEBPATH}themes/{$THEMENAME}/{$AUTOMAS_FAVICON|escape}">
    <link rel="icon" href="{$WEBPATH}themes/{$THEMENAME}/{$AUTOMAS_FAVICON|escape}" type="image/x-icon">
    <link rel="stylesheet" href="{$WEBPATH}themes/{$THEMENAME}/css/branding.css">
    <link rel="stylesheet" href="{$WEBPATH}themes/{$THEMENAME}/css/icons.css">
    <link rel="stylesheet" href="{$WEBPATH}themes/{$THEMENAME}/css/theme.css">
    <script src="{$WEBCOMMON}js/base.js"></script>
    <script src="{$WEBCOMMON}js/iframe.js"></script>
</head>
<body class="popup-body">
{$CONTENT}
</body>
</html>
