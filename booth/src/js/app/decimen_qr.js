/* SPDX-License-Identifier: AGPL-3.0-or-later
 * Copyright (c) 2026 Andreas Rottmann
 *
 * Decimen-Download im Abschlussbildschirm. Dieses Modul kapselt ausschließlich
 * die neue Bild-Übergabe an /api/decimen/prepare und verändert weder den
 * Renderer noch die vorhandenen Decimen-Senderdateien.
 */
(function ($) {
  "use strict";

  window.PB = window.PB || {};
  const PB = window.PB;

  const SENDER_URL = "decimen/sender-iframe.html";
  const RECEIVER_QR_URL = "decimen/webserver_reciever.png";
  let prepared = null;

  function t(key, fallback) {
    return typeof window.pbT === "function" ? window.pbT(key, fallback) : fallback;
  }

  function $area() {
    return $("#decimen_download_area");
  }

  function $modal() {
    return $("#decimen_download_modal");
  }

  function setStatus(message, isError) {
    const $status = $("#decimen_download_status");
    $status.text(message || "").toggleClass("text-warning", !!isError);
  }

  function resetReceiverQr() {
    const $img = $("#decimen_receiver_qr");
    const $placeholder = $("#decimen_receiver_placeholder");

    $img
      .off("load.pbDecimen error.pbDecimen")
      .on("load.pbDecimen", function () {
        $img.removeClass("d-none");
        $placeholder.addClass("d-none");
      })
      .on("error.pbDecimen", function () {
        $img.addClass("d-none");
        $placeholder.removeClass("d-none");
      })
      .attr("src", RECEIVER_QR_URL + "?_=" + Date.now());

    // Die Datei wird erst später durch den Betreiber abgelegt. Bis dahin ist
    // der schwarze Platzhalter bewusst sichtbar.
    $img.addClass("d-none");
    $placeholder.removeClass("d-none");
  }

  function startSender(source) {
    const iframe = document.getElementById("decimen_animated_qr");
    if (!iframe || !source) return;

    const send = function () {
      try {
        iframe.contentWindow.postMessage({
          type: "decimen:set-image",
          src: source.src,
          name: source.name || "foto.jpg",
        }, window.location.origin);
      } catch (err) {
        console.warn("[Decimen] Bild konnte nicht an Sender übergeben werden:", err);
        setStatus(t("capture.finish.decimen.error", "The animated QR code could not be prepared."), true);
      }
    };

    iframe.onload = send;
    // Die große Modalansicht hält die QR-Module gut lesbar. 20 Bilder/s
    // sind auf Handykameras robuster als eine noch schnellere Animation.
    iframe.src = SENDER_URL + "?fps=20&_=" + Date.now();
  }

  function stopSender() {
    const iframe = document.getElementById("decimen_animated_qr");
    if (!iframe) return;
    iframe.onload = null;
    iframe.src = "about:blank";
  }

  function openModal() {
    const modal = $modal();
    if (!modal.length) return;

    if (window.bootstrap?.Modal) {
      window.bootstrap.Modal.getOrCreateInstance(modal[0]).show();
    } else {
      modal.modal("show");
    }
  }

  function closeModal() {
    const modal = $modal();
    if (!modal.length) return;

    if (window.bootstrap?.Modal) {
      window.bootstrap.Modal.getInstance(modal[0])?.hide();
    } else {
      modal.modal("hide");
    }
  }

  function bindModal() {
    const modal = $modal();
    if (!modal.length) return;

    modal
      .off("shown.bs.modal.pbDecimen hidden.bs.modal.pbDecimen")
      .on("shown.bs.modal.pbDecimen", function () {
        resetReceiverQr();
        if (!prepared) {
          setStatus(t("capture.finish.decimen.error", "The animated QR code could not be prepared."), true);
          return;
        }

        setStatus(t("capture.finish.decimen.preparing", "Preparing QR code…"), false);
        startSender(prepared);
        setStatus("", false);
      })
      .on("hidden.bs.modal.pbDecimen", function () {
        stopSender();
      });
  }

  PB.decimenQr = PB.decimenQr || {
    async prepareImage(imagePath) {
      prepared = null;
      if (!imagePath || typeof PB.postJson !== "function") {
        throw new Error("missing_image_path_or_json_api");
      }

      const response = await PB.postJson("api/decimen/prepare", {
        image_path: String(imagePath),
      });

      if (!response || response.ok !== true || !response.src) {
        throw new Error(response?.error || "decimen_prepare_failed");
      }

      prepared = {
        src: String(response.src),
        name: String(response.name || "foto.jpg"),
      };
      return prepared;
    },

    show() {
      const area = $area();
      if (!area.length) return;

      area.removeClass("d-none");
      bindModal();
      $("#decimen_open_modal")
        .off("click.pbDecimen")
        .on("click.pbDecimen", openModal);
    },

    clear() {
      prepared = null;
      $area().addClass("d-none");
      $("#decimen_open_modal").off("click.pbDecimen");
      setStatus("", false);
      closeModal();
      stopSender();
    },
  };
})(jQuery);
