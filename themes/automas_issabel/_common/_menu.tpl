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
{literal}
<script type="text/javascript">
$(document).ready(function(){
    $("#export_button").hover(
      function () { $(this).addClass("exportBorder"); },
      function () {
          $(this).removeClass("exportBorder exportBackground");
          $(this).attr("aria-expanded","false");
          $("#subMenuExport").addClass("neo-display-none");
      }
    );
    $("#neo-table-button-download-right").click(function () {
        if ($(this).attr("aria-expanded") == "false") {
            var exportPosition = $('#export_button').position();
            $("#subMenuExport").css({top: (exportPosition.top + 41) + "px", left: (exportPosition.left - 3) + "px"});
            $(this).attr("aria-expanded","true");
            $("#export_button").addClass("exportBackground").attr("aria-expanded","true");
            $("#subMenuExport").removeClass("neo-display-none");
        } else {
            $("#subMenuExport").addClass("neo-display-none");
            $("#export_button").removeClass("exportBackground").attr("aria-expanded","false");
            $(this).attr("aria-expanded","false");
        }
    });
    $("#subMenuExport").hover(
      function () {
        $(this).removeClass("neo-display-none");
        $("#export_button").attr("aria-expanded","true").addClass("exportBackground");
      },
      function () {
        $(this).addClass("neo-display-none");
        $("#export_button").removeClass("exportBackground").attr("aria-expanded","false");
      }
    );
    $('#header_open_sidebar, a.chat-close').click(function (e) {
        $('div.page-container').toggleClass('chat-visible');
        if (typeof toggle_sidebar_menu === 'function') { toggle_sidebar_menu(true); }
        e.stopPropagation();
    });
});
function removeNeoDisplayOnMouseOut(ref){ $(ref).find('div').addClass('neo-display-none'); }
function removeNeoDisplayOnMouseOver(ref){ $(ref).find('div').removeClass('neo-display-none'); }
</script>
{/literal}

<input type="hidden" id="lblRegisterCm" value="{$lblRegisterCm|escape}">
<input type="hidden" id="lblRegisteredCm" value="{$lblRegisteredCm|escape}">
<input type="hidden" id="userMenuColor" value="{$MENU_COLOR|escape}">
<input type="hidden" id="lblSending_request" value="{$SEND_REQUEST|escape}">
<input type="hidden" id="toolTip_addBookmark" value="{$ADD_BOOKMARK|escape}">
<input type="hidden" id="toolTip_removeBookmark" value="{$REMOVE_BOOKMARK|escape}">
<input type="hidden" id="toolTip_addingBookmark" value="{$ADDING_BOOKMARK|escape}">
<input type="hidden" id="toolTip_removingBookmark" value="{$REMOVING_BOOKMARK|escape}">
<input type="hidden" id="toolTip_hideTab" value="{$HIDE_IZQTAB|escape}">
<input type="hidden" id="toolTip_showTab" value="{$SHOW_IZQTAB|escape}">
<input type="hidden" id="toolTip_hidingTab" value="{$HIDING_IZQTAB|escape}">
<input type="hidden" id="toolTip_showingTab" value="{$SHOWING_IZQTAB|escape}">
<input type="hidden" id="amount_char_label" value="{$AMOUNT_CHARACTERS|escape}">
<input type="hidden" id="save_note_label" value="{$MSG_SAVE_NOTE|escape}">
<input type="hidden" id="get_note_label" value="{$MSG_GET_NOTE|escape}">
<input type="hidden" id="issabel_theme_name" value="{$THEMENAME|escape}">
<input type="hidden" id="lbl_no_description" value="{$LBL_NO_STICKY|escape}">

<aside class="sidebar-menu">
    <header class="logo-env">
        <div class="logo">
            <a href="index.php">
                <img src="{$WEBPATH}themes/{$THEMENAME}/{$AUTOMAS_LOGO_SIDEBAR|escape}" alt="{$AUTOMAS_COMPANY_NAME|escape}">
            </a>
        </div>
        <div class="sidebar-collapse">
            <a href="#" class="sidebar-collapse-icon" aria-label="Toggle sidebar"><i class="entypo-menu"></i></a>
        </div>
        <div class="sidebar-mobile-menu">
            <a href="#" class="sidebar-mobile-toggle" aria-label="Open menu"><i class="entypo-menu"></i></a>
        </div>
    </header>

    <ul id="main-menu">
        <li id="search">
            <form method="get" action="">
                <input type="text" id="search_module_issabel" name="search_module_issabel" class="search-input" placeholder="{$MODULES_SEARCH|escape}">
                <button type="submit" aria-label="{$MODULES_SEARCH|escape}"><i class="entypo-search"></i></button>
            </form>
        </li>
        {foreach from=$arrMainMenu key=idMenu item=menu name=menuMain}
            <li class="{if $idMenu eq $idMainMenuSelected}active opened{/if}">
                <a href="index.php?menu={$idMenu|escape}">
                    <i class="{$menu.icon|escape}"></i>
                    <span>{$menu.Name|escape}</span>
                </a>
                <ul>
                    {foreach from=$menu.children key=idSubMenu item=subMenu}
                        <li class="{if $idSubMenu eq $idSubMenuSelected}active opened{/if}">
                            <a href="index.php?menu={$idSubMenu|escape}"><span>{$subMenu.Name|escape}</span></a>
                            {if $subMenu.children}
                                <ul>
                                    {foreach from=$subMenu.children key=idSubMenu2 item=subMenu2}
                                        <li class="{if $idSubMenu2 eq $idSubMenu2Selected}active{/if}">
                                            <a href="index.php?menu={$idSubMenu2|escape}"><span>{$subMenu2.Name|escape}</span></a>
                                        </li>
                                    {/foreach}
                                </ul>
                            {/if}
                        </li>
                    {/foreach}
                </ul>
            </li>
        {/foreach}
        {$SHORTCUT}
    </ul>
</aside>

<div class="main-content">
<header class="app-header">
    <button type="button" class="header-menu-toggle sidebar-mobile-toggle" aria-label="Open menu"><i class="entypo-menu"></i></button>
    <div class="app-header-copy">
        <span class="app-header-kicker">{$AUTOMAS_COMPANY_NAME|escape}</span>
        <strong class="app-header-title">{$AUTOMAS_DASHBOARD_HEADING|escape}</strong>
    </div>
    <ul class="user-info">
        <li id="header_notification_bar" class="dropdown notifications">
            <a data-toggle="dropdown" href="#" aria-label="Notifications"><i id="notibell" class="fa fa-bell-o {$ANIMATE_NOTIFICATION|escape}"></i></a>
            <ul class="dropdown-menu dropdown-menu-right">
                <li class="dropdown-label">{$NOTIFICATIONS.LBL_NOTIFICATION_SYSTEM|escape}</li>
                {foreach from=$NOTIFICATIONS.NOTIFICATIONS_PUBLIC item=NOTI}
                    <li id="notiitem{$NOTI.id|escape}" class="{if $NOTI.level == 'info'}notification-info{elseif $NOTI.level == 'warning'}notification-warning{elseif $NOTI.level == 'error'}notification-danger{/if}">
                        <a href="#" onclick="readNoti('{$NOTI.id|escape:'javascript'}')">{$NOTI.content|escape}</a>
                    </li>
                {foreachelse}
                    <li><p>{$NOTIFICATIONS.TXT_NO_NOTIFICATIONS|escape}</p></li>
                {/foreach}
                <li class="dropdown-label">{$NOTIFICATIONS.LBL_NOTIFICATION_USER|escape}</li>
                {foreach from=$NOTIFICATIONS.NOTIFICATIONS_PRIVATE item=NOTI}
                    <li class="{if $NOTI.level == 'info'}notification-info{elseif $NOTI.level == 'warning'}notification-warning{elseif $NOTI.level == 'error'}notification-danger{/if}">
                        <a href="#">{$NOTI.content|escape}</a>
                    </li>
                {foreachelse}
                    <li><p>{$NOTIFICATIONS.TXT_NO_NOTIFICATIONS|escape}</p></li>
                {/foreach}
            </ul>
        </li>
        {if $ISSABEL_PANELS}
        <li id="header_open_sidebar"><a href="#" data-toggle="chat" data-collapse-sidebar="1" aria-label="Panels"><i class="fa fa-th-list"></i></a></li>
        {/if}
        <li class="profile-info dropdown">
            <a href="#" class="dropdown-toggle" data-toggle="dropdown">
                <img src="{$WEBPATH}themes/{$THEMENAME}/images/Icon-user.png" alt="" class="img-circle" width="32" height="32">
                <span>{$USER_LOGIN|escape}</span>
            </a>
            <ul class="dropdown-menu">
                <li class="dropdown-label">{$USER_LOGIN|escape}</li>
                <li><a href="#" class="setadminpassword">{$CHANGE_PASSWORD|escape}</a></li>
                <li><a href="index.php?logout=yes">{$LOGOUT|escape}</a></li>
            </ul>
        </li>
    </ul>
</header>

<nav class="breadcrumb bc-2" aria-label="Breadcrumb">
    <ol>
    {foreach from=$BREADCRUMB item=value name=menu}
        {if $smarty.foreach.menu.last}
            <li class="active"><strong>{$value|escape}</strong></li>
        {else}
            <li>{$value|escape}</li>
        {/if}
    {/foreach}
    </ol>
    <div class="breadcrumb-tools">
        <a href="#" onclick="popUp('help/?id_nodo={if !empty($idSubMenu2Selected)}{$idSubMenu2Selected|escape:'url'}&name_nodo={$nameSubMenu2Selected|escape:'url'}{else}{$idSubMenuSelected|escape:'url'}&name_nodo={$nameSubMenuSelected|escape:'url'}{/if}','1000','460')" aria-label="Help">
            <i class="fa fa-support"></i>
        </a>
        <a id="togglestickynote1" href="#" aria-label="Notes"><i class="fa fa-sticky-note"></i></a>
    </div>
</nav>

<div id="neo-contentbox">
    <div id="neo-contentbox-maincolumn">
        <input type="hidden" id="issabel_framework_module_id" value="{if empty($idSubMenu2Selected)}{$idSubMenuSelected|escape}{else}{$idSubMenu2Selected|escape}{/if}">
        <input type="hidden" id="issabel_framework_webCommon" value="{$WEBCOMMON|escape}">
        <div class="neo-module-content">
