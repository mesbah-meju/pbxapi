<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="utf-8">
    <title>{$titulo|escape}</title>
    <link rel="stylesheet" href="{$WEBPATH}themes/{$THEMENAME}/css/branding.css">
    <link rel="stylesheet" href="{$WEBPATH}themes/{$THEMENAME}/css/theme.css">
</head>
<frameset cols="20%,80%" border="1">
    <frame src="frameLeft.php?id_nodo={$id_nodo|escape:'url'}" name="navegacion" noresize>
    <frame src="frameRight.php?id_nodo={$id_nodo|escape:'url'}&name_nodo={$name_nodo|escape:'url'}" name="contenido" class="mainHelp" noresize>
</frameset>
</html>
