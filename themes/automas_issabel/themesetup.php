<?php
/* vim: set expandtab tabstop=4 softtabstop=4 shiftwidth=4:
  Codificación: UTF-8
  +----------------------------------------------------------------------+
  | Issabel version 0.5                                                  |
  | http://www.issabel.org                                               |
  +----------------------------------------------------------------------+
  | Copyright (c) 2006 Palosanto Solutions S. A.                         |
  +----------------------------------------------------------------------+
  | The contents of this file are subject to the General Public License  |
  | (GPL) Version 2 (the "License"); you may not use this file except in |
  | compliance with the License.                                         |
  +----------------------------------------------------------------------+
  | Automas theme setup preserves Issabel menu, ACL and session behavior |
  | and assigns branding from /etc/automasapi/theme.conf.                |
  +----------------------------------------------------------------------+
*/

require_once dirname(__FILE__) . '/branding.php';

function themeSetup(&$smarty, $selectedMenu, $pdbACL, $pACL, $idUser)
{
    $lang = get_language();
    $arrMainMenu = $smarty->get_template_vars('arrMainMenu');

    foreach ($arrMainMenu as $idMenu => $arrMenuItem) {
        $arrMainMenu[$idMenu]['icon'] = setIcon($idMenu);
    }

    $idMainMenuSelected = $smarty->get_template_vars('idMainMenuSelected');
    $MAX_ITEMS_VISIBLES = 7;

    if (count($arrMainMenu) > $MAX_ITEMS_VISIBLES) {
        $tempMenulist = array();
        $idxMainMenu = NULL;
        foreach ($arrMainMenu as $key => $value) {
            if ($key == $idMainMenuSelected) {
                $idxMainMenu = count($tempMenulist);
            }
            $tempMenulist[] = array($key, $value);
        }
        if (!is_null($idxMainMenu) && $idxMainMenu >= $MAX_ITEMS_VISIBLES) {
            $menuitem = array_splice($tempMenulist, $idxMainMenu, 1);
            array_splice($tempMenulist, $MAX_ITEMS_VISIBLES - 1, 0, $menuitem);
            $arrMainMenu = array();
            foreach ($tempMenulist as $menuitem) {
                $arrMainMenu[$menuitem[0]] = $menuitem[1];
            }
        }
        unset($tempMenulist);
    }

    $branding = automas_theme_branding();
    $smarty->assign('arrMainMenu', $arrMainMenu);
    $smarty->assign('LANG', $lang);
    $smarty->assign(array(
        'ABOUT_ISSABEL2' => _tr('About Issabel'),
        'HELP' => _tr('HELP'),
        'USER_LOGIN' => $_SESSION['issabel_user'],
        'USER_ID' => $idUser,
        'CHANGE_PASSWORD' => _tr('Change Password'),
        'MODULES_SEARCH' => _tr('Search modules'),
        'ADD_BOOKMARK' => _tr('Add Bookmark'),
        'REMOVE_BOOKMARK' => _tr('Remove Bookmark'),
        'ADDING_BOOKMARK' => _tr('Adding Bookmark'),
        'REMOVING_BOOKMARK' => _tr('Removing Bookmark'),
        'HIDING_IZQTAB' => _tr('Hiding left panel'),
        'SHOWING_IZQTAB' => _tr('Loading left panel'),
        'HIDE_IZQTAB' => _tr('Hide left panel'),
        'SHOW_IZQTAB' => _tr('Load left panel'),
        'viewMenuTab' => getStatusNeoTabToggle($pdbACL, $idUser),
        'MENU_COLOR' => getMenuColorByMenu($pdbACL, $idUser),
        'IMG_BOOKMARKS' => menuIsBookmark($pdbACL, $idUser, $selectedMenu) ? 'bookmarkon.png' : 'bookmark.png',
        'SHORTCUT' => loadShortcut($pdbACL, $idUser, $smarty),
        'BREADCRUMB' => setBreadcrumb($arrMainMenu, $selectedMenu),
        'NOTIFICATIONS' => loadSystemNotifications($pdbACL, $idUser),
        'AUTOMAS_COMPANY_NAME' => $branding['company_name'],
        'AUTOMAS_PRODUCT_NAME' => $branding['product_name'],
        'AUTOMAS_WEBSITE' => $branding['website'],
        'AUTOMAS_LOGO_LOGIN' => $branding['logo_login'],
        'AUTOMAS_LOGO_SIDEBAR' => $branding['logo_sidebar'],
        'AUTOMAS_FAVICON' => $branding['favicon'],
        'AUTOMAS_COPYRIGHT_YEAR' => $branding['copyright_year'],
        'AUTOMAS_COLOR_PRIMARY' => $branding['color_primary'],
    ));
}

function setIcon($idMenu)
{
    switch ($idMenu) {
        case 'manager': return 'fa fa-cog';
        case 'system': return 'fa fa-laptop';
        case 'email_admin': return 'fa fa-envelope';
        case 'security': return 'fa fa-lock';
        case 'pbxconfig': return 'fa fa-phone';
        case 'fax': return 'fa fa-print';
        case 'reports': return 'fa fa-bar-chart-o';
        case 'im': return 'fa fa-comments';
        case 'agenda': return 'fa fa-book';
        case 'my_extension': return 'fa fa-fax';
        case 'addons': return 'fa fa-cubes';
        case 'extras': return 'fa fa-plus';
        default: return 'fa fa-caret-right';
    }
}

function setBreadcrumb($arrMainMenu, $currentMenu)
{
    foreach ($arrMainMenu as $key => $value) {
        $breadcrumb = array();
        array_push($breadcrumb, $value['Name']);
        if ($key == $currentMenu) {
            return $breadcrumb;
        }

        foreach ($arrMainMenu[$key]['children'] as $akey) {
            if (count($breadcrumb) > 1) {
                array_pop($breadcrumb);
            }
            array_push($breadcrumb, $akey['Name']);
            if ($akey['id'] == $currentMenu) {
                return $breadcrumb;
            }

            if ($akey['HasChild']) {
                foreach ($akey['children'] as $bkey => $bvalue) {
                    if ($bkey == $currentMenu) {
                        array_push($breadcrumb, $bvalue['Name']);
                        return $breadcrumb;
                    }
                }
            }
        }
    }
}

function loadSystemNotifications($pdbACL, $idUser)
{
    require_once 'libs/paloSantoNotification.class.php';

    $pNot = new paloNotification($pdbACL);
    return array(
        'LBL_NOTIFICATION_SYSTEM' => _tr('System'),
        'LBL_NOTIFICATION_USER' => _tr('User'),
        'NOTIFICATIONS_PUBLIC' => $pNot->listPublicNotifications(3),
        'NOTIFICATIONS_PRIVATE' => $pNot->listUserNotifications($idUser, 3),
        'TXT_NO_NOTIFICATIONS' => _tr('No notifications'),
    );
}
