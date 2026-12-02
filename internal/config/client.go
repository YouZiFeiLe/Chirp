package config

type ClientEndpoints struct {
	APIBaseURL            string `json:"api_base_url"`
	HealthURL             string `json:"health_url"`
	AuthorizationURL      string `json:"authorization_url"`
	RegistrationURL       string `json:"registration_url"`
	TokenURL              string `json:"token_url"`
	DeviceStartURL        string `json:"device_start_url"`
	DevicePollURL         string `json:"device_poll_url"`
	DeviceCancelURL       string `json:"device_cancel_url"`
	DeviceVerificationURL string `json:"device_verification_url"`
	GroupBaseURL          string `json:"group_base_url"`
}

// Endpoints builds the discovery response from a validated public origin.
func Endpoints(origin string) ClientEndpoints {
	return ClientEndpoints{
		APIBaseURL:            origin + "/",
		HealthURL:             origin + "/healthz",
		AuthorizationURL:      origin + "/",
		RegistrationURL:       origin + "/register",
		TokenURL:              origin + "/api/client/exchange",
		DeviceStartURL:        origin + "/api/client/device/start",
		DevicePollURL:         origin + "/api/client/device/poll",
		DeviceCancelURL:       origin + "/api/client/device/cancel",
		DeviceVerificationURL: origin + "/device",
		GroupBaseURL:          origin + "/v1/group",
	}
}
