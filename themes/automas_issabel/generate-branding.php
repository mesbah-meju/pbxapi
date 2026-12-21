<?php
/**
 * Generate branding.css and Smarty branding assigns from the single live config.
 */
require_once dirname(__FILE__) . '/branding.php';

$themeRoot = dirname(__FILE__);
$branding = automas_theme_branding();

function automas_tpl_escape($value)
{
    return str_replace(array('\\', '"'), array('\\\\', '\\"'), $value);
}

$css = ":root {\n"
    . "  --automas-primary: {$branding['color_primary']};\n"
    . "  --automas-primary-dark: {$branding['color_primary_dark']};\n"
    . "  --automas-sidebar: {$branding['color_sidebar']};\n"
    . "  --automas-header: {$branding['color_header']};\n"
    . "  --automas-bg: {$branding['color_bg']};\n"
    . "  --automas-surface: {$branding['color_surface']};\n"
    . "  --automas-text: {$branding['color_text']};\n"
    . "  --automas-muted: {$branding['color_muted']};\n"
    . "  --automas-border: {$branding['color_border']};\n"
    . "  --automas-danger: {$branding['color_danger']};\n"
    . "  --automas-success: {$branding['color_success']};\n"
    . "}\n";

$tpl = '{assign var="AUTOMAS_COMPANY_NAME" value="' . automas_tpl_escape($branding['company_name']) . "\"}\n"
    . '{assign var="AUTOMAS_PRODUCT_NAME" value="' . automas_tpl_escape($branding['product_name']) . "\"}\n"
    . '{assign var="AUTOMAS_WEBSITE" value="' . automas_tpl_escape($branding['website']) . "\"}\n"
    . '{assign var="AUTOMAS_LOGIN_TEXT" value="' . automas_tpl_escape($branding['login_text']) . "\"}\n"
    . '{assign var="AUTOMAS_ABOUT_LABEL" value="' . automas_tpl_escape($branding['about_label']) . "\"}\n"
    . '{assign var="AUTOMAS_PASSWORD_LABEL" value="' . automas_tpl_escape($branding['password_label']) . "\"}\n"
    . '{assign var="AUTOMAS_WEBSITE_LABEL" value="' . automas_tpl_escape($branding['website_label']) . "\"}\n"
    . '{assign var="AUTOMAS_DASHBOARD_HEADING" value="' . automas_tpl_escape($branding['dashboard_heading']) . "\"}\n"
    . '{assign var="AUTOMAS_LOGO_LOGIN" value="' . automas_tpl_escape($branding['logo_login']) . "\"}\n"
    . '{assign var="AUTOMAS_LOGO_SIDEBAR" value="' . automas_tpl_escape($branding['logo_sidebar']) . "\"}\n"
    . '{assign var="AUTOMAS_FAVICON" value="' . automas_tpl_escape($branding['favicon']) . "\"}\n"
    . '{assign var="AUTOMAS_COPYRIGHT_YEAR" value=$smarty.now|date_format:"%Y"}' . "\n";

if (file_put_contents($themeRoot . '/css/branding.css', $css) === false) {
    fwrite(STDERR, "Unable to write branding.css\n");
    exit(1);
}
if (file_put_contents($themeRoot . '/_common/_branding.tpl', $tpl) === false) {
    fwrite(STDERR, "Unable to write _branding.tpl\n");
    exit(1);
}
echo "branding generated\n";
