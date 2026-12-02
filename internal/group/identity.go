package group

import (
	"encoding/base64"
	"fmt"
	"net/http"
	"strings"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/httpresponse"
	v5 "gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

func (h *roomHub) validateIdentityRequest(m store.Member, device v5.Device, key string, r Request) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	policy := *h.identityPolicy
	identity := store.AdmissionIdentity(m, r.EntryID)
	if r.Operation == "join" || r.Operation == "admit_prepare" {
		return r.Binding != nil && r.Binding.Identity == identity && r.Binding.MLSKey == key && r.Binding.Device.Hash() == device.Hash() && r.Binding.Validate(policy, time.Now()) == nil
	}
	if r.ServerID != h.serverID {
		return true // apply returns GROUP_CHANGED, including after a server restart.
	}
	p := h.members[identity]
	if p == nil && h.pending != nil && strings.HasPrefix(r.Operation, "admit_") {
		p = h.pending.target.members[identity]
	}
	if p == nil && (r.Operation == "admit_status" || r.Operation == "admit_cancel") {
		return true
	}
	if p == nil || p.Binding == nil || p.Binding.Device.Hash() != device.Hash() || p.Binding.Validate(policy, time.Now()) != nil {
		return false
	}
	// A legitimate membership change can overtake a signed package in flight.
	// Let apply reject its stale round with 409 so clients resynchronize; checking
	// that signature against the new roster would misreport an identity attack.
	if r.SessionID != h.sessionID || r.Generation != h.generation {
		return true
	}
	if r.Operation != "package" && r.Operation != "ack" && r.Operation != "rotation_package" && r.Operation != "rotation_ack" {
		return true
	}
	// The initial round uses epoch zero. Later epochs belong to rotation proofs.
	if strings.HasPrefix(r.Operation, "rotation_") != (r.KeyEpoch != 0) {
		return false
	}
	bindings := make([]v5.EntryBinding, 0, len(h.members))
	for _, peer := range h.members {
		if peer.Binding == nil {
			return false
		}
		bindings = append(bindings, *peer.Binding)
	}
	roster := v5.RosterHash(bindings)
	groupID := fmt.Sprintf("%s/%s/%s/%d", h.roomID, h.serverID, h.sessionID, h.generation)
	if r.KeyEpoch > 0 {
		groupID += fmt.Sprintf("/key/%d", r.KeyEpoch)
	}
	if r.Operation == "package" || r.Operation == "rotation_package" {
		proof := r.Offer
		packet, err := base64.StdEncoding.Strict().DecodeString(r.KeyPackage)
		return err == nil && proof != nil && proof.GroupID == groupID && proof.KeyEpoch == r.KeyEpoch && proof.PolicyHash == policy.Hash() && proof.RosterHash == roster && proof.KeyPackageHash == v5.Hash(packet) && v5.Verify(key, proof.Signature, proof.Message())
	}
	proof := r.Ready
	return proof != nil && proof.GroupID == groupID && proof.KeyEpoch == r.KeyEpoch && proof.PolicyHash == policy.Hash() && proof.RosterHash == roster && proof.Confirmation == r.Confirmation && v5.Verify(key, proof.Signature, proof.Message())
}

func (s *Server) verifyIdentity(w http.ResponseWriter, r *http.Request, hub *roomHub, member store.Member, key string, request Request) bool {
	device, err := s.db.LoginDevice(r.Context(), member.ID, member.LoginID)
	if err != nil || hub.identityPolicy.Allows(device, time.Now()) != nil {
		httpresponse.Error(w, 403, "DEVICE_IDENTITY_REQUIRED", "本设备没有有效的房间身份授权")
		return false
	}
	if !hub.validateIdentityRequest(member, device, key, request) {
		httpresponse.Error(w, 403, "V5_IDENTITY_INVALID", "身份绑定或配钥证明无效")
		return false
	}
	return true
}
