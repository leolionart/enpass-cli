// After the app updates the files, the browser shows the new pages but keeps the old permissions and scripts
// until the extension is loaded again. Nothing of the new version can be relied on here.
const { version } = await (await fetch(chrome.runtime.getURL('manifest.json'), { cache: 'no-store' })).json();
if (version === chrome.runtime.getManifest().version) {
  await import('./popup.js');
} else {
  chrome.runtime.reload();
}
