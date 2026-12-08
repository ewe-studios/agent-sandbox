const fallback = document.querySelector("main a");
const target = Array.from(document.querySelectorAll("main a")).find(
  (link) => link.hash === window.location.hash,
);
window.location.replace((target ?? fallback).href);
