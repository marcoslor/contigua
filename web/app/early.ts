/** Before the first picture: a tab that was in touch when it was reloaded has the ground it had. */
try {
  if (sessionStorage.getItem("contigua-in-touch")) document.documentElement.dataset["state"] = "on";
} catch { /* no storage: the usual ground */ }
