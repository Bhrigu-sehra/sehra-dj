import { useState } from "react";
import { Loader2 } from "lucide-react";
import { JellyfinClient, normalizeServer } from "../api/jellyfin";
import { friendlyError, useApp } from "../state";

export function Login() {
  const { signedIn } = useApp();
  const [server, setServer] = useState(localStorage.getItem("sehra.lastServer") ?? "");
  const [user, setUser] = useState("");
  const [pass, setPass] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const submit = async (e: React.FormEvent) => {
    e.preventDefault();
    const base = normalizeServer(server);
    if (!base) { setError("That server address doesn't look right."); return; }
    setBusy(true);
    setError(null);
    try {
      let id = localStorage.getItem("sehra.deviceId");
      if (!id) { id = crypto.randomUUID(); localStorage.setItem("sehra.deviceId", id); }
      const c = new JellyfinClient(base, id);
      await c.publicInfo();
      const auth = await c.signIn(user.trim(), pass);
      localStorage.setItem("sehra.lastServer", server.trim());
      signedIn(c, auth.User.Name);
    } catch (err) {
      setError(friendlyError(err));
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="login">
      <form className="login-card" onSubmit={submit}>
        <img className="login-logo" src="./icon.png" alt="" />
        <h1>Sehra DJ</h1>
        <p className="muted">Sign in to your Jellyfin server</p>
        <label>Server address
          <input className="input" placeholder="192.168.1.20:8096 or nas.tailnet.ts.net:8096" value={server}
            onChange={(e) => setServer(e.target.value)} autoFocus={!server} spellCheck={false} />
        </label>
        <label>Username
          <input className="input" value={user} onChange={(e) => setUser(e.target.value)} autoFocus={!!server} spellCheck={false} autoCapitalize="off" />
        </label>
        <label>Password
          <input className="input" type="password" value={pass} onChange={(e) => setPass(e.target.value)} />
        </label>
        {error && <div className="login-error">{error}</div>}
        <button className="btn primary big wide" type="submit" disabled={busy || !server || !user}>
          {busy ? <Loader2 className="spin" size={18} /> : "Sign in"}
        </button>
      </form>
    </div>
  );
}
