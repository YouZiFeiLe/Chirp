package application

import (
	"encoding/json"
	"net/http/httptest"
	"strings"
	"testing"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/telemetry"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testadmin"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testclient"
)

func TestMaintenanceFromAdminToClientAndBack(t *testing.T) {
	ctx := t.Context()
	cfg, _ := testApplicationConfig(t)
	db, err := store.Open(ctx, cfg.DatabasePath)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	app, err := openTestApplication(t, db, cfg)
	if err != nil {
		t.Fatal(err)
	}
	app.Start(ctx)
	defer app.Close()
	cookie := testadmin.Session(t, db)
	m, token, err := testclient.AddMember(ctx, db, "Voice member")
	if err != nil {
		t.Fatal(err)
	}
	client := testclient.MustLatest(t, db, "macos")
	request := func(method, path, body, role string, want int, out any) string {
		t.Helper()
		r := httptest.NewRequest(method, cfg.PublicOrigin+path, strings.NewReader(body))
		r.Header.Set("Origin", cfg.PublicOrigin)
		r.Header.Set("Content-Type", "application/json")
		switch role {
		case "admin", "other-origin":
			r.AddCookie(cookie)
			if role == "other-origin" {
				r.Header.Set("Origin", "https://another.example")
			}
		case "client":
			testclient.SetHeaders(r, client)
			r.Header.Set("Authorization", "Bearer "+token)
		}
		w := httptest.NewRecorder()
		app.ServeHTTP(w, r)
		if w.Code != want {
			t.Fatalf("%s %s got %d want %d: %s", method, path, w.Code, want, w.Body)
		}
		if out != nil {
			if err := json.Unmarshal(w.Body.Bytes(), out); err != nil {
				t.Fatal(err)
			}
		}
		return w.Body.String()
	}
	const runtime = "/admin/api/runtime"
	const maintenance = "/admin/api/maintenance"
	const on = `{"revision":0,"minutes":10}`
	const preflight = "/v1/rooms/" + store.DefaultRoomID + "/preflight"
	const seq = `{"join_sequence":1}`
	request("GET", runtime, "", "client", 401, nil)
	request("GET", "/admin/assets/runtime.js", "", "admin", 200, nil)
	request("GET", "/admin/assets/runtime-chart.js", "", "client", 401, nil)
	request("GET", "/admin/assets/runtime-chart.js", "", "admin", 200, nil)
	request("PUT", maintenance, on, "other-origin", 403, nil)
	for _, bad := range []string{`{}`, `{"revision":0}`, `{"minutes":0}`, `{"revision":0,"minutes":1441}`, `{"revision":0,"minutes":1,"extra":true}`} {
		request("PUT", maintenance, bad, "admin", 400, nil)
	}
	type state struct {
		Revision    uint64
		ServerTime  int64 `json:"server_time"`
		Maintenance store.MaintenanceWindow
	}
	var before, after, repeat state
	request("GET", "/v1/state", "", "client", 200, &before)
	var proof struct {
		Proof string `json:"preflight_proof"`
	}
	request("POST", preflight, seq, "client", 200, &proof)
	request("PUT", maintenance, on, "admin", 200, nil)
	request("PUT", maintenance, on, "admin", 409, nil)
	request("GET", "/v1/state", "", "client", 200, &after)
	request("GET", "/v1/state", "", "client", 200, &repeat)
	if before.Maintenance.Active || after.Revision <= before.Revision || repeat.Revision != after.Revision || after.ServerTime <= 0 || !after.Maintenance.Active || after.Maintenance.Revision != 1 {
		t.Fatal(before, after, repeat)
	}
	join := `{"join_sequence":1,"preflight_proof":"` + proof.Proof + `"}`
	for _, p := range []struct{ path, body string }{{"preflight", seq}, {"join", join}, {"reserve", join}} {
		if !strings.Contains(request("POST", "/v1/rooms/"+store.DefaultRoomID+"/"+p.path, p.body, "client", 503, nil), "MAINTENANCE_ACTIVE") {
			t.Fatal(p.path)
		}
	}
	var report struct {
		HTTP                         telemetry.HTTPStats
		GoMemory                     uint64 `json:"go_memory_bytes"`
		SampledAtMS                  int64  `json:"sampled_at_ms"`
		Drain                        string
		Groups, Transfers, Authority map[string]any
		Store                        store.RuntimeStats
	}
	raw := request("GET", runtime, "", "admin", 200, &report)
	if report.HTTP.Totals.ServerErrors != 3 || report.HTTP.Latency.Count != 7 || report.GoMemory == 0 || report.SampledAtMS <= 0 || report.Store.MaxConnections == 0 {
		t.Fatal(raw)
	}
	if report.Drain != "ready" || report.Groups == nil || report.Transfers == nil || report.Authority == nil || report.Store.Maintenance != after.Maintenance {
		t.Fatal(raw)
	}
	for _, private := range []string{m.ID, token, cookie.Value, "Voice member", cfg.DatabasePath} {
		if strings.Contains(raw, private) {
			t.Fatal("runtime contains private details")
		}
	}
	request("PUT", maintenance, `{"revision":1,"minutes":0}`, "admin", 200, nil)
	request("GET", runtime, "", "admin", 200, &report)
	if report.Drain != "off" || report.Store.Maintenance.Active {
		t.Fatal(report)
	}
	request("POST", preflight, seq, "client", 200, nil)
	if _, err = db.JoinRoom(ctx, m, store.DefaultRoomID, 1, 0); err != nil {
		t.Fatal(err)
	}
	request("PUT", maintenance, `{"revision":2,"minutes":1}`, "admin", 200, nil)
	request("GET", runtime, "", "admin", 200, &report)
	if report.Drain != "draining" || report.Store.Admissions != 1 {
		t.Fatal(report)
	}
}
