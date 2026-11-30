// Site view counter: records this visit, then shows the total in the footer.
// Fails silently — the counter stays hidden if the API is unavailable.
(async () => {
  const url = "https://tjxx0uyvij.execute-api.us-east-2.amazonaws.com/dev/view-count";
  try {
    await fetch(url, { method: "PUT" });
    const res = await fetch(url);
    if (!res.ok) return;
    const { view_count } = await res.json();
    if (view_count == null) return;
    document.getElementById("view_count").textContent = Number(view_count).toLocaleString();
    document.getElementById("views").hidden = false;
  } catch (_) {
    /* ignore */
  }
})();
