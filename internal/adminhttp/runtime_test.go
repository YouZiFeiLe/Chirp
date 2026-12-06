package adminhttp

import (
	"errors"
	"testing"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/authorization"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/group"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/httpapi"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/room"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

func TestMaintenanceCountsRemovedRoomsAndRejectsPartialMediaState(t *testing.T) {
	db, media, handler := newAdminTestServer(t)
	if err := db.DeleteRoom(t.Context(), "room-2"); err != nil {
		t.Fatal(err)
	}
	media.participants = map[string][]room.Participant{"room-2": {{ID: "departing"}}, "unmanaged": {{ID: "unrelated"}}, store.DefaultRoomID: {}}
	adminRequest(t, handler, "PUT", "/admin/api/maintenance", `{"revision":0,"minutes":5}`, 200)
	read := func() runtimeReport {
		return decodeAdmin[runtimeReport](t, adminRequest(t, handler, "GET", "/admin/api/runtime", "", 200))
	}
	v := read()
	if v.MediaParticipants == nil || *v.MediaParticipants != 1 || v.Drain == "ready" {
		t.Fatal(v)
	}
	media.err = errors.New("media unavailable")
	v = read()
	if v.MediaParticipants != nil || v.Drain != "unknown" {
		t.Fatal(v)
	}
}

func TestDrainRequiresCompleteIdleSnapshot(t *testing.T) {
	idle := func() runtimeReport {
		return runtimeReport{
			Store:  store.RuntimeStats{Maintenance: store.MaintenanceWindow{Active: true}},
			Groups: &group.RuntimeStats{}, Transfers: &httpapi.RuntimeStats{Limit: 1}, Authority: &authorization.RuntimeStats{}, MediaParticipants: new(int),
		}
	}
	v := idle()
	if v.drainStatus() != "ready" {
		t.Fatal(v)
	}
	v.Store.Maintenance.Active = false
	if v.drainStatus() != "off" {
		t.Fatal(v)
	}
	for name, change := range map[string]func(*runtimeReport){
		"authority": func(v *runtimeReport) { v.Authority = nil },
		"media":     func(v *runtimeReport) { v.MediaParticipants = nil },
		"groups":    func(v *runtimeReport) { v.Groups = nil },
		"files":     func(v *runtimeReport) { v.Transfers = nil },
		"storage":   func(v *runtimeReport) { v.Transfers.Limit = 0 },
	} {
		v := idle()
		change(&v)
		if v.drainStatus() != "unknown" {
			t.Error(name)
		}
	}
	for name, change := range map[string]func(*runtimeReport){
		"cleanup":      func(v *runtimeReport) { v.Store.UnfinishedOperations = 1 },
		"reservations": func(v *runtimeReport) { v.Store.Reservations = 1 },
		"distribution": func(v *runtimeReport) { v.Store.Deliveries = 1 },
		"upload":       func(v *runtimeReport) { v.Store.Uploads = 1 },
		"waiting":      func(v *runtimeReport) { v.Groups.Waiting = 1 },
		"preparing":    func(v *runtimeReport) { v.Groups.PendingJoins = 1 },
		"media":        func(v *runtimeReport) { *v.MediaParticipants = 1 },
		"transfers":    func(v *runtimeReport) { v.Transfers.InFlight = 1 },
		"files":        func(v *runtimeReport) { v.Transfers.ActiveFiles = 1 },
	} {
		v := idle()
		change(&v)
		if v.drainStatus() != "draining" {
			t.Error(name)
		}
	}
}
