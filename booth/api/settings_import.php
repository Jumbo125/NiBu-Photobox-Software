<?php
// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Andreas Rottmann
declare(strict_types=1);

require __DIR__ . '/cors.php';

function settings_import_response(array $data, int $status = 200): void {
  http_response_code($status);
  header('Content-Type: application/json; charset=utf-8');
  header('Cache-Control: no-store, no-cache, must-revalidate, max-age=0');
  echo json_encode($data, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);
  exit;
}

if (($_SERVER['REQUEST_METHOD'] ?? 'GET') !== 'POST') {
  header('Allow: POST');
  settings_import_response(['ok' => false, 'error' => 'POST required.'], 405);
}

if (!class_exists('ZipArchive')) {
  settings_import_response(['ok' => false, 'error' => 'ZIP support is not available on this server.'], 500);
}

$upload = $_FILES['zip'] ?? null;
if (!is_array($upload) || ($upload['error'] ?? UPLOAD_ERR_NO_FILE) !== UPLOAD_ERR_OK) {
  settings_import_response(['ok' => false, 'error' => 'No valid ZIP file was uploaded.'], 400);
}

$uploadSize = (int) ($upload['size'] ?? 0);
if ($uploadSize <= 0 || $uploadSize > 5 * 1024 * 1024) {
  settings_import_response(['ok' => false, 'error' => 'The ZIP file must be between 1 byte and 5 MB.'], 400);
}

$boothRoot = realpath(dirname(__DIR__));
if ($boothRoot === false) {
  settings_import_response(['ok' => false, 'error' => 'The booth directory is not available.'], 500);
}

// Must stay in sync with settings_export.php. Only these paths can be imported.
$allowedFiles = [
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
$allowedLookup = array_fill_keys($allowedFiles, true);

$zip = new ZipArchive();
$zipOpen = false;
$prepared = [];
$temporaryFiles = [];
$committed = [];

try {
  if ($zip->open((string) $upload['tmp_name']) !== true) {
    throw new RuntimeException('The uploaded file is not a valid ZIP archive.');
  }
  $zipOpen = true;

  $totalUncompressedSize = 0;
  $seen = [];
  for ($index = 0; $index < $zip->numFiles; $index++) {
    $relativePath = str_replace('\\', '/', (string) $zip->getNameIndex($index));
    if (!isset($allowedLookup[$relativePath])) {
      continue;
    }
    if (isset($seen[$relativePath])) {
      throw new RuntimeException('The ZIP archive contains a configuration file more than once.');
    }
    $seen[$relativePath] = true;

    $stat = $zip->statIndex($index);
    $size = (int) ($stat['size'] ?? -1);
    if ($size < 0 || $size > 2 * 1024 * 1024) {
      throw new RuntimeException('A configuration file in the ZIP archive is too large.');
    }
    $totalUncompressedSize += $size;
    if ($totalUncompressedSize > 10 * 1024 * 1024) {
      throw new RuntimeException('The ZIP archive contains too much configuration data.');
    }

    $contents = $zip->getFromIndex($index);
    if (!is_string($contents)) {
      throw new RuntimeException('A configuration file could not be read from the ZIP archive.');
    }
    $contents = preg_replace('/^\xEF\xBB\xBF/', '', $contents) ?? $contents;

    try {
      $decoded = json_decode($contents, true, 512, JSON_THROW_ON_ERROR);
    } catch (JsonException $exception) {
      throw new RuntimeException('The ZIP archive contains invalid JSON configuration data.');
    }
    if (!is_array($decoded)) {
      throw new RuntimeException('Every imported configuration file must contain a JSON object or array.');
    }

    $targetPath = $boothRoot . DIRECTORY_SEPARATOR
      . str_replace('/', DIRECTORY_SEPARATOR, $relativePath);
    $targetDirectory = dirname($targetPath);
    if (!is_dir($targetDirectory) && !mkdir($targetDirectory, 0775, true) && !is_dir($targetDirectory)) {
      throw new RuntimeException('A target directory for the configuration import could not be created.');
    }
    $resolvedTargetDirectory = realpath($targetDirectory);
    $rootPrefix = rtrim($boothRoot, DIRECTORY_SEPARATOR) . DIRECTORY_SEPARATOR;
    if ($resolvedTargetDirectory === false || strncmp($resolvedTargetDirectory . DIRECTORY_SEPARATOR, $rootPrefix, strlen($rootPrefix)) !== 0) {
      throw new RuntimeException('An invalid target directory was requested for the configuration import.');
    }

    $temporaryPath = tempnam($targetDirectory, 'settings_import_');
    if ($temporaryPath === false || file_put_contents($temporaryPath, $contents, LOCK_EX) !== strlen($contents)) {
      if ($temporaryPath !== false) @unlink($temporaryPath);
      throw new RuntimeException('A temporary configuration file could not be written.');
    }

    $temporaryFiles[] = $temporaryPath;
    $prepared[] = [
      'relative' => $relativePath,
      'target' => $targetPath,
      'temporary' => $temporaryPath,
    ];
  }
  $zip->close();
  $zipOpen = false;

  if ($prepared === []) {
    throw new RuntimeException('The ZIP archive does not contain any supported settings files.');
  }

  $backupSuffix = '.settings_import_' . date('Ymd_His') . '_' . bin2hex(random_bytes(4)) . '.bak';
  foreach ($prepared as $file) {
    $backupPath = null;
    if (is_file($file['target'])) {
      $backupPath = $file['target'] . $backupSuffix;
      if (!@rename($file['target'], $backupPath)) {
        throw new RuntimeException('An existing configuration file could not be backed up.');
      }
    }

    if (!@rename($file['temporary'], $file['target'])) {
      if ($backupPath !== null && is_file($backupPath)) {
        @rename($backupPath, $file['target']);
      }
      throw new RuntimeException('An imported configuration file could not be activated.');
    }

    $temporaryFiles = array_values(array_diff($temporaryFiles, [$file['temporary']]));
    $committed[] = [
      'target' => $file['target'],
      'backup' => $backupPath,
      'relative' => $file['relative'],
    ];
  }

  settings_import_response([
    'ok' => true,
    'imported' => array_column($committed, 'relative'),
  ]);
} catch (Throwable $exception) {
  foreach (array_reverse($committed) as $file) {
    if (is_file($file['target'])) @unlink($file['target']);
    if ($file['backup'] !== null && is_file($file['backup'])) {
      @rename($file['backup'], $file['target']);
    }
  }

  if ($zipOpen) $zip->close();
  foreach ($temporaryFiles as $temporaryPath) {
    @unlink($temporaryPath);
  }

  settings_import_response(['ok' => false, 'error' => $exception->getMessage()], 400);
} finally {
  if ($zipOpen) $zip->close();
  foreach ($temporaryFiles as $temporaryPath) {
    @unlink($temporaryPath);
  }
}
