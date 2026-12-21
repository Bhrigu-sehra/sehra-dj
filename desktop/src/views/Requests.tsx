import { useEffect, useState } from "react";
import { Check, Inbox, Loader2, Send, Trash2, Undo2, X } from "lucide-react";
import { SongRequest, deleteRequest, loadRequests, sendRequest, setRequestStatus } from "../api/requests";
import { friendlyError, useApp } from "../state";

/** "Request a song": a small form, opened from search. */
export function RequestSongModal() {
  const { requestDraft, setRequestDraft, client, say, bumpRequests } = useApp();
  const [song, setSong] = useState("");
  const [artist, setArtist] = useState("");
  const [note, setNote] = useState("");
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    if (requestDraft === null) return;
    setSong(requestDraft); setArtist(""); setNote(""); setBusy(false);
  }, [requestDraft]);

  if (requestDraft === null) return null;
  const close = () => setRequestDraft(null);
  const submit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!song.trim() || !client) return;
    setBusy(true);
    try {
      await sendRequest(client, { song, artist, note });
      say("Request sent. You'll see it marked Added once it's in the library.");
      bumpRequests();
      close();
    } catch (err) {
      say(friendlyError(err));
      setBusy(false);
    }
  };

  return (
    <div className="modal-back" onMouseDown={(e) => e.target === e.currentTarget && close()}>
      <form className="modal" onSubmit={submit}>
        <div className="modal-head"><h3>Request a song</h3><button type="button" className="icon-btn" onClick={close} aria-label="Close"><X size={20} /></button></div>
        <div className="modal-body request-form">
          <p className="muted">Can't find a song? Send a request and it will be added to the library.</p>
          <label>Song name
            <input className="input" autoFocus value={song} onChange={(e) => setSong(e.target.value)} placeholder="e.g. 8 Asle" />
          </label>
          <label>Singer (optional)
            <input className="input" value={artist} onChange={(e) => setArtist(e.target.value)} placeholder="e.g. Sukha" />
          </label>
          <label>Note (optional)
            <input className="input" value={note} onChange={(e) => setNote(e.target.value)} placeholder="Album, link, or which version" />
          </label>
          <button className="btn primary big wide" type="submit" disabled={busy || !song.trim()}>
            {busy ? <Loader2 className="spin" size={18} /> : <><Send size={16} /> Send request</>}
          </button>
        </div>
      </form>
    </div>
  );
}

function when(iso: string) {
  const d = new Date(iso);
  return isNaN(+d) ? "" : d.toLocaleDateString(undefined, { day: "numeric", month: "short" });
}

/** The list of requests. Everyone sees their own; the owner sees everybody's and can mark them added. */
export function RequestsModal() {
  const { requestsOpen, setRequestsOpen, client, admin, userName, say, setRequestDraft, requestsVersion, bumpRequests } = useApp();
  const [list, setList] = useState<SongRequest[] | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (!requestsOpen || !client) return;
    setList(null); setError(null);
    loadRequests(client, admin, userName).then(setList, (e) => setError(friendlyError(e)));
  }, [requestsOpen, client, admin, userName, requestsVersion]);

  if (!requestsOpen) return null;
  const close = () => setRequestsOpen(false);
  const act = async (fn: () => Promise<void>, done: string) => {
    try { await fn(); say(done); bumpRequests(); } catch (e) { say(friendlyError(e)); }
  };

  return (
    <div className="modal-back" onMouseDown={(e) => e.target === e.currentTarget && close()}>
      <div className="modal wide">
        <div className="modal-head">
          <h3>{admin ? "Song requests" : "My requests"}</h3>
          <button className="icon-btn" onClick={close} aria-label="Close"><X size={20} /></button>
        </div>
        <div className="modal-body">
          {admin && <p className="muted">Requests from everyone who uses Sehra DJ. Add the song to your music folder, then tap Added so they know.</p>}
          <button className="btn primary request-new" onClick={() => { close(); setRequestDraft(""); }}><Send size={16} /> Request a song</button>
          {error && <p className="muted">{error}</p>}
          {list === null && !error && <div className="center"><Loader2 className="spin" /></div>}
          {list?.length === 0 && (
            <div className="empty-requests"><Inbox size={28} /><span>No requests yet.</span></div>
          )}
          {list?.map((r) => (
            <div key={`${r.userId}-${r.id}`} className={`request-row ${r.status}`}>
              <div className="request-main">
                <div className="request-title">{r.song}{r.artist && <span className="muted"> · {r.artist}</span>}</div>
                <div className="request-sub muted">
                  {admin && <>{r.by} · </>}{when(r.at)}{r.note && <> · {r.note}</>}
                </div>
              </div>
              <span className={`pill ${r.status}`}>{r.status === "added" ? "Added" : "Waiting"}</span>
              {admin && (r.status === "waiting"
                ? <button className="icon-btn" title="Mark as added" onClick={() => act(() => setRequestStatus(client!, r, "added"), "Marked as added")}><Check size={18} /></button>
                : <button className="icon-btn" title="Mark as waiting" onClick={() => act(() => setRequestStatus(client!, r, "waiting"), "Marked as waiting")}><Undo2 size={18} /></button>)}
              {(admin || r.status === "waiting") && (
                <button className="icon-btn" title="Remove request" onClick={() => act(() => deleteRequest(client!, r), "Request removed")}><Trash2 size={18} /></button>
              )}
            </div>
          ))}
        </div>
      </div>
    </div>
  );
}
