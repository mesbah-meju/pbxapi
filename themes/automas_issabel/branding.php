<?php
/**
 * Load Automas theme branding from the single live configuration.
 * Falls back to the packaged defaults when the live file is absent.
 */
function automas_theme_parse_branding_file($path)
{
    $values = array();
    if (!is_readable($path)) {
        return $values;
    }
    $lines = file($path, FILE_IGNORE_NEW_LINES);
    if (!is_array($lines)) {
        return $values;
    }
    foreach ($lines as $line) {
        $line = trim($line);
        if ($line === '' || $line[0] === '#' || $line[0] === ';') {
            continue;
        }
        $pos = strpos($line, '=');
        if ($pos === false) {
            continue;
        }
        $key = strtolower(trim(substr($line, 0, $pos)));
        $value = trim(substr($line, $pos + 1));
        if ($key !== '') {
            $values[$key] = $value;
        }
    }
    return $values;
}

function automas_theme_safe_asset($path, $fallback)
{
    $path = str_replace('\\', '/', (string)$path);
    $path = ltrim($path, '/');
    if ($path === '' || strpos($path, '..') !== false || !preg_match('#^[A-Za-z0-9._/-]+$#', $path)) {
        return $fallback;
    }
    return $path;
}

function automas_theme_safe_color($value, $fallback)
{
    $value = trim((string)$value);
    if (preg_match('/^#([A-Fa-f0-9]{3}|[A-Fa-f0-9]{6})$/', $value)) {
        return $value;
    }
    return $fallback;
}

function automas_theme_safe_text($value, $fallback)
{
    $value = trim(strip_tags((string)$value));
    $value = preg_replace('/\s+/', ' ', $value);
    if ($value === '') {
        return $fallback;
    }
    return $value;
}

function automas_theme_branding()
{
    $defaults = array(
        'company_name' => 'Automas Technologies',
        'product_name' => 'Automas PBX',
        'website' => 'https://www.automas.com.bd/',
        'login_text' => 'Sign in to Automas PBX',
        'about_label' => 'About Automas PBX',
        'password_label' => 'Change Automas PBX Password',
        'website_label' => 'Automas Technologies',
        'dashboard_heading' => 'Automas PBX',
        'logo_login' => 'images/issabel_logo_mini.png',
        'logo_sidebar' => 'images/issabel_logo_mini2.png',
        'favicon' => 'favicon.ico',
        'color_primary' => '#f15a24',
        'color_primary_dark' => '#c44512',
        'color_sidebar' => '#0b1f3a',
        'color_header' => '#ffffff',
        'color_bg' => '#f3f6fb',
        'color_surface' => '#ffffff',
        'color_text' => '#1a2332',
        'color_muted' => '#5b6b7c',
        'color_border' => '#d5deea',
        'color_danger' => '#b91c1c',
        'color_success' => '#047857',
    );
    $merged = $defaults;
    foreach (array(__DIR__ . '/branding.conf', '/etc/automasapi/theme.conf') as $file) {
        $merged = array_merge($merged, automas_theme_parse_branding_file($file));
    }
    $merged['logo_login'] = automas_theme_safe_asset($merged['logo_login'], $defaults['logo_login']);
    $merged['logo_sidebar'] = automas_theme_safe_asset($merged['logo_sidebar'], $defaults['logo_sidebar']);
    $merged['favicon'] = automas_theme_safe_asset($merged['favicon'], $defaults['favicon']);
    foreach (array_keys($defaults) as $key) {
        if (strpos($key, 'color_') === 0) {
            $merged[$key] = automas_theme_safe_color($merged[$key], $defaults[$key]);
        }
    }
    $website = trim((string)$merged['website']);
    if (!preg_match('#^https?://#i', $website)) {
        $website = $defaults['website'];
    }
    $merged['website'] = $website;
    foreach (array('company_name', 'product_name', 'login_text', 'about_label', 'password_label', 'website_label', 'dashboard_heading') as $key) {
        $merged[$key] = automas_theme_safe_text($merged[$key], $defaults[$key]);
    }
    $merged['copyright_year'] = date('Y');
    return $merged;
}

function automas_theme_apply_smarty_branding(&$smarty)
{
    if (function_exists('_tr')) {
        _tr('About Issabel');
        _tr('Change Issabel Password');
        _tr('Change Password');
    }
    $branding = automas_theme_branding();
    $smarty->assign(array(
        'AUTOMAS_COMPANY_NAME' => $branding['company_name'],
        'AUTOMAS_PRODUCT_NAME' => $branding['product_name'],
        'AUTOMAS_WEBSITE' => $branding['website'],
        'AUTOMAS_LOGIN_TEXT' => $branding['login_text'],
        'AUTOMAS_ABOUT_LABEL' => $branding['about_label'],
        'AUTOMAS_PASSWORD_LABEL' => $branding['password_label'],
        'AUTOMAS_WEBSITE_LABEL' => $branding['website_label'],
        'AUTOMAS_DASHBOARD_HEADING' => $branding['dashboard_heading'],
        'AUTOMAS_LOGO_LOGIN' => $branding['logo_login'],
        'AUTOMAS_LOGO_SIDEBAR' => $branding['logo_sidebar'],
        'AUTOMAS_FAVICON' => $branding['favicon'],
        'AUTOMAS_COPYRIGHT_YEAR' => $branding['copyright_year'],
        'AUTOMAS_COLOR_PRIMARY' => $branding['color_primary'],
        'ABOUT_ISSABEL2' => $branding['about_label'],
        'ABOUT_ISSABEL' => $branding['about_label'],
        'CHANGE_PASSWORD' => $branding['password_label'],
        'IssabelWebsite' => $branding['website_label'],
    ));
}
