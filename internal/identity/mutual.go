package identity

// MutualRoom is a deterministic public context, not a membership authority.
// Every actual roster entry still needs its certificate and possession proof.
// Device trust is established independently by SAS on each client.
func MutualRoom(origin, roomID string) RoomPolicy {
	return RoomPolicy{Origin: origin, RoomID: roomID, TrustID: Hash(Message("Chirp mutual room v5", origin, roomID)), Version: 1, Members: []string{}, RevokedDevices: []string{}, NotBefore: 1, NotAfter: 253402300799, Signer: Device{Certificates: []Certificate{}}}
}

// IsMutual checks every field that contributes to the room policy digest.
func (p RoomPolicy) IsMutual() bool {
	if p.Origin == "" || p.RoomID == "" || len(p.Origin) > 2048 || len(p.RoomID) > 64 {
		return false
	}
	want := MutualRoom(p.Origin, p.RoomID)
	return p.TrustID == want.TrustID && p.Version == want.Version &&
		p.NotBefore == want.NotBefore && p.NotAfter == want.NotAfter &&
		p.OwnerKey == "" && p.PreviousHash == "" && p.Signature == "" &&
		len(p.Members) == 0 && len(p.RevokedDevices) == 0 &&
		p.Signer.AccountKey == "" && len(p.Signer.Certificates) == 0
}
