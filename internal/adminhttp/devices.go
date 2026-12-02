package adminhttp

import (
	"errors"
	"net/http"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/httprequest"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/httpresponse"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

func (s *Server) adminDevices(w http.ResponseWriter, r *http.Request) {
	devices, err := s.store.Devices(r.Context(), r.PathValue("id"))
	if err != nil {
		s.adminStoreError(w, r, err)
		return
	}
	httpresponse.JSON(w, 200, devices)
}

func (s *Server) adminRevokeDevice(w http.ResponseWriter, r *http.Request) {
	key, ok := httprequest.DeviceKey(r.PathValue("device"))
	if !ok {
		httpresponse.Error(w, http.StatusBadRequest, "BAD_REQUEST", "设备公钥无效")
		return
	}
	if err := s.store.AdminRevokeDevice(r.Context(), r.PathValue("id"), key); err != nil {
		if errors.Is(err, store.ErrNotFound) {
			httpresponse.Error(w, http.StatusNotFound, "NOT_FOUND", "未找到设备")
			return
		}
		s.adminStoreError(w, r, err)
		return
	}
	// Group and media monitors reconcile the exact invalidated login. Revoking
	// an offline issuer must not remove a still-valid online descendant.
	s.audit(r, "admin.device_revoked", "target_member_id", r.PathValue("id"))
	w.WriteHeader(204)
}

func (s *Server) adminBlacklist(w http.ResponseWriter, r *http.Request) {
	v, err := s.store.Blacklist(r.Context())
	if err != nil {
		s.internalError(w, r, err)
		return
	}
	httpresponse.JSON(w, 200, v)
}
