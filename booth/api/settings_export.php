<?php
// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Andreas Rottmann
declare(strict_types=1);

require __DIR__ . '/cors.php';

if (($_SERVER['REQUEST_METHOD'] ?? 'GET') !== 'GET') {
  http_response_code(405);
  header('Allow: GET');
  exit;
}

if (!class_exists('ZipArchive')) {
  http_response_code(500);
  header('Content-Type: text/plain; charset=utf-8');
  echo 'ZIP support is not available on this server.';
  exit;
}

/**
 * Exports only configuration files exposed by the settings dialogs. The
 * explicit list prevents this download endpoint from exposing arbitrary files.
 */
$boothRoot = realpath(dirname(__DIR__));
if ($boothRoot === false) {
  http_response_code(500);
  exit;
}

$files = [
  'config/config/config.json',
  'config/config/active_event_config.json',
  'config/config/camera_config.json',
  'config/config/render_config.json',
  'config/config/pythonServerStart_config.json',
  'config/config/print_config.json',
  'tools/python_portable/server_config.json',
  'tools/camerabridge/APIServer/ApiServer_settings.json',
  'tools/camerabridge/Worker/appsettings.json',
];

$tmpZip = tempnam(sys_get_temp_dir(), 'photobooth_settings_');
if ($tmpZip === false) {
  http_response_code(500);
  header('Content-Type: text/plain; charset=utf-8');
  echo 'Could not create a temporary ZIP file.';
  exit;
}

$zip = new ZipArchive();
$zipOpen = false;
try {
  if ($zip->open($tmpZip, ZipArchive::CREATE | ZipArchive::OVERWRITE) !== true) {
    throw new RuntimeException('Could not create ZIP archive.');
  }
  $zipOpen = true;

  $addedFiles = 0;
  foreach ($files as $relativePath) {
    $path = $boothRoot . DIRECTORY_SEPARATOR . str_replace('/', DIRECTORY_SEPARATOR, $relativePath);
    $realPath = realpath($path);

    // Missing optional files are simply not part of the export.
    if ($realPath === false || !is_file($realPath) || is_link($realPath)) {
      continue;
    }

    // Defense in depth: all listed files must still resolve below booth/.
    $rootPrefix = rtrim($boothRoot, DIRECTORY_SEPARATOR) . DIRECTORY_SEPARATOR;
    if (strncmp($realPath, $rootPrefix, strlen($rootPrefix)) !== 0) {
      continue;
    }

    if (!$zip->addFile($realPath, $relativePath)) {
      throw new RuntimeException('Could not add configuration file to ZIP.');
    }
    $addedFiles++;
  }

  $zip->close();
  $zipOpen = false;

  if ($addedFiles === 0 || !is_file($tmpZip)) {
    throw new RuntimeException('No configuration files are available for export.');
  }

  $filename = 'photobooth-settings-' . date('Y-m-d_H-i-s') . '.zip';
  header('Content-Type: application/zip');
  header('Content-Disposition: attachment; filename="' . $filename . '"');
  header('Content-Length: ' . (string) filesize($tmpZip));
  header('Cache-Control: no-store, no-cache, must-revalidate, max-age=0');
  header('X-Content-Type-Options: nosniff');

  $output = fopen($tmpZip, 'rb');
  if ($output === false) {
    throw new RuntimeException('Could not read ZIP archive.');
  }
  fpassthru($output);
  fclose($output);
} catch (Throwable $exception) {
  if ($zipOpen) {
    $zip->close();
  }
  if (!headers_sent()) {
    http_response_code(500);
    header('Content-Type: text/plain; charset=utf-8');
  }
  echo 'Settings export could not be created.';
} finally {
  @unlink($tmpZip);
}
