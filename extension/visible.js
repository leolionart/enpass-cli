// The website decides how a frame of the extension is shown. It could make it see-through or cover it to steal
// a click, so a choice only counts after the browser itself has seen all of it uncovered for a moment.
export function watchVisible(element) {
  let since = null;
  new IntersectionObserver((entries) => {
    since = entries.at(-1).isVisible ? since ?? performance.now() : null;
  }, { trackVisibility: true, delay: 100, threshold: [0, 0.5, 1] }).observe(element);
  return (milliseconds) => since !== null && performance.now() - since >= milliseconds;
}
