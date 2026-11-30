// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Andreas Rottmann

(function ($) {
  "use strict";

  function message(key, fallback) {
    return typeof window.pbT === "function" ? window.pbT(key, fallback) : fallback;
  }

  function showImportMessage(text, type) {
    if (typeof window.showMsg === "function") {
      window.showMsg(text, type);
    } else if (window.PB && typeof window.PB.showMsg === "function") {
      window.PB.showMsg(text, type);
    } else {
      window.alert(text);
    }
  }

  $(document)
    .off("click.pbSettingsImport", "#btnImportSettings")
    .on("click.pbSettingsImport", "#btnImportSettings", function () {
      $("#settingsImportFile").trigger("click");
    })
    .off("change.pbSettingsImport", "#settingsImportFile")
    .on("change.pbSettingsImport", "#settingsImportFile", function () {
      const input = this;
      const file = input.files && input.files[0];
      input.value = "";
      if (!file) return;

      if (!/\.zip$/i.test(file.name)) {
        showImportMessage(
          message("overlay.settings.import.invalid_file", "Please select a ZIP file."),
          "warning",
        );
        return;
      }

      const $button = $("#btnImportSettings");
      $button.prop("disabled", true);
      const data = new FormData();
      data.append("zip", file);

      $.ajax({
        url: "api/settings_import.php",
        method: "POST",
        data,
        processData: false,
        contentType: false,
        dataType: "json",
      })
        .done(function (response) {
          if (!response || !response.ok) {
            showImportMessage(
              response && response.error
                ? response.error
                : message("overlay.settings.import.error", "Settings could not be imported."),
              "danger",
            );
            return;
          }

          showImportMessage(
            message(
              "overlay.settings.import.success",
              "Settings imported. Reloading the interface…",
            ),
            "success",
          );
          window.setTimeout(function () {
            window.location.reload();
          }, 500);
        })
        .fail(function (xhr) {
          const error = xhr.responseJSON && xhr.responseJSON.error;
          showImportMessage(
            error || message("overlay.settings.import.error", "Settings could not be imported."),
            "danger",
          );
        })
        .always(function () {
          $button.prop("disabled", false);
        });
    });
})(jQuery);
