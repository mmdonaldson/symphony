// Only the authenticated Phoenix page includes this adapter.
window.addEventListener("DOMContentLoaded", () => {
  const Console = {
    mounted() {
      this.runs = new Map();
      this.update = window.mountConsole(this.el, payload =>
        new Promise((resolve, reject) => {
          const timer = setTimeout(() => reject(new Error(
            "The response timed out. Check the session before retrying."
          )), 7000);
          this.pushEvent("control", payload, reply => {
            clearTimeout(timer);
            if (reply?.ok) resolve();
            else reject(new Error(reply?.error || "No confirmation received."));
          });
        })
      );
      this.handleEvent("runs", ({order, changed}) => {
        for (const run of changed) this.runs.set(run.id, run);
        this.runs = new Map(order.map(id => [id, this.runs.get(id)]));
        this.update([...this.runs.values()]);
        this.update.connected(true);
      });
      this.pushEvent("ready", {});
    },
    disconnected() { this.update.connected(false); },
    reconnected() { this.pushEvent("ready", {}); },
    destroyed() { this.update.destroy(); }
  };
  const live = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, {
    hooks: {Console},
    params: {_csrf_token: document.querySelector("meta[name='csrf-token']").content}
  });
  live.connect();
});
