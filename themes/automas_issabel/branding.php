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

function automas_theme_branding()
{
    $defaults = array(
        'company_name' => 'Automas Technologies',
        'product_name' => 'Automas PBX',
        'website' => 'https://www.automas.com.bd/',
        'logo_login' => 'images/issabel_logo_mini.png',
        'logo_sidebar' => 'images/issabel_logo_mini2.png',
        'favicon' => 'favicon.ico',
        'color_primary' => '#f15a24',
        'color_primary_dark' => '#c44512',
        'color_sidebar' => '#10151b',
        'color_header' => '#ffffff',
        'color_bg' => '#eef1f4',
        'color_surface' => '#ffffff',
        'color_text' => '#1a1f26',
        'color_muted' => '#5c6770',
        'color_border' => '#d7dee6',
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
    $merged['company_name'] = trim(strip_tags((string)$merged['company_name']));
    $merged['product_name'] = trim(strip_tags((string)$merged['product_name']));
    if ($merged['company_name'] === '') {
        $merged['company_name'] = $defaults['company_name'];
    }
    if ($merged['product_name'] === '') {
        $merged['product_name'] = $defaults['product_name'];
    }
    $merged['copyright_year'] = date('Y');
    return $merged;
}
