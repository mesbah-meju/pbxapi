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
<html lang="{$LANG|default:'en'|escape}">
<head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <meta name="referrer" content="same-origin">
    <title>{$AUTOMAS_DASHBOARD_HEADING|escape} | {$AUTOMAS_COMPANY_NAME|escape}</title>
    <link rel="icon" href="{$WEBPATH}themes/{$THEMENAME}/{$AUTOMAS_FAVICON|escape}" type="image/x-icon">
    <link rel="shortcut icon" href="{$WEBPATH}themes/{$THEMENAME}/{$AUTOMAS_FAVICON|escape}">
    <link rel="stylesheet" href="{$WEBPATH}themes/{$THEMENAME}/css/branding.css">
    <link rel="stylesheet" href="{$WEBPATH}themes/{$THEMENAME}/css/icons.css">
    <link rel="stylesheet" href="{$WEBPATH}themes/{$THEMENAME}/css/theme.css">
    <link rel="stylesheet" media="screen" type="text/css" href="{$WEBPATH}libs/js/sticky_note/sticky_note.css">
    {$HEADER_LIBS_JQUERY}
    <script type="text/javascript" src="libs/js/base.js"></script>
    <script type="text/javascript" src="libs/js/sticky_note/sticky_note.js"></script>
    <script type="text/javascript" src="libs/js/iframe.js"></script>
    {$HEADER}
    {$HEADER_MODULES}
</head>
<body class="mainBody app-screen" {$BODYPARAMS}>
<div class="page-container">
    {$MENU}
    {if !empty($mb_message)}
        <div class="div_msg_errors" id="message_error">
            {if !empty($mb_title)}
                <div class="div_msg_errors_title"><strong>{$mb_title|escape}</strong></div>
            {/if}
            <div class="div_msg_errors_dismiss"><button type="button" class="icon-button" onclick="hide_message_error();" aria-label="Close">×</button></div>
            <div class="div_msg_errors_content" {if empty($mb_title)}style="margin-left: 0;"{/if}>{$mb_message}</div>
        </div>
    {/if}
    {$CONTENT}
        </div>
    </div>
</div>
</div>
</div>

<div id="neo-sticky-note">
    <div id="neo-sticky-note-text"></div>
    <div id="neo-sticky-note-text-edit">
        <textarea id="neo-sticky-note-textarea"></textarea>
        <div id="neo-sticky-note-text-char-count"></div>
        <input type="button" value="{$SAVE_NOTE|escape}" id="neo-submit-button">
        <div id="auto-popup">AutoPopUp <input type="checkbox" id="neo-sticky-note-auto-popup" value="1"></div>
    </div>
    <div id="neo-sticky-note-text-edit-delete"></div>
</div>

<footer class="app-footer">
    <span>{$AUTOMAS_PRODUCT_NAME|escape}</span>
    <a href="{$AUTOMAS_WEBSITE|escape}" rel="noopener noreferrer" target="_blank">{$AUTOMAS_COMPANY_NAME|escape}</a>
    <span>© {$AUTOMAS_COPYRIGHT_YEAR|escape}</span>
    <span>© {$AUTOMAS_COPYRIGHT_YEAR|escape} {$AUTOMAS_COMPANY_NAME|escape}. {$AUTOMAS_PRODUCT_NAME|escape} includes Issabel software, licensed under the <a href="http://www.opensource.org/licenses/gpl-license.php" rel="noopener noreferrer" target="_blank">GPL</a>.</span>
</footer>
<div id="automas-branding" hidden data-product="{$AUTOMAS_PRODUCT_NAME|escape}" data-company="{$AUTOMAS_COMPANY_NAME|escape}" data-about="{$AUTOMAS_ABOUT_LABEL|escape}" data-password="{$AUTOMAS_PASSWORD_LABEL|escape}" data-website="{$AUTOMAS_WEBSITE_LABEL|escape}" data-dashboard="{$AUTOMAS_DASHBOARD_HEADING|escape}" data-login="{$AUTOMAS_LOGIN_TEXT|escape}"></div>

{if $ISSABEL_PANELS}
<div id="chat" class="fixed">
    <div class="chat-inner">
        <h2 class="chat-header">
            <a href="#" class="chat-close" aria-label="Close">×</a>
            <span id="panel-header-text">{$LBL_ISSABEL_PANELS_SIDEBAR|escape}</span>
        </h2>
        <div id="issabel-panels" class="panel-group joined">
            {foreach from=$ISSABEL_PANELS key=panelname item=paneldata name=issabelpanel}
            <div class="panel">
                <div class="panel-heading">
                    <h4 class="panel-title">
                        <a data-toggle="collapse" data-parent="#issabel-panels" href="#issabel-panel-{$panelname|escape}">
                            {if $paneldata.iconclass}
                                <i class="{$paneldata.iconclass|escape}"></i>
                            {elseif $paneldata.icon}
                                <img alt="" src="{$paneldata.icon|escape}" width="15">
                            {else}
                                <i class="fa fa-file-o"></i>
                            {/if}
                            <span>{$paneldata.title|escape}</span>
                        </a>
                    </h4>
                </div>
                <div id="issabel-panel-{$panelname|escape}" class="panel-collapse collapse{if $smarty.foreach.issabelpanel.first} in{/if}">
                    <div class="panel-body">{$paneldata.content}</div>
                </div>
            </div>
            {/foreach}
        </div>
    </div>
</div>
{/if}
{if $AUTO_POPUP eq '1'}
{literal}
<script type="text/javascript">
$(document).ready(function() {
    $("#neo-sticky-note-auto-popup").prop("checked", true);
    $("#togglestickynote1").click();
});
</script>
{/literal}
{/if}
<script src="{$WEBPATH}themes/{$THEMENAME}/js/theme.js"></script>
<script src="{$WEBPATH}themes/{$THEMENAME}/js/automas-branding.js"></script>
<script src="{$WEBPATH}themes/{$THEMENAME}/js/automas-dashboard.js"></script>
</body>
</html>
