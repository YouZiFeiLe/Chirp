package httprequest

import (
	"bytes"
	"encoding/base64"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestObjectRequiresExactFieldsAndOneBoundedObject(t *testing.T) {
	for _, tc := range []struct {
		name, body string
		valid      bool
	}{
		{"valid", " \n{\"id\":1} ", true},
		{"duplicate", `{"id":1,"id":2}`, false},
		{"alias", `{"ID":1}`, false},
		{"extra", `{"id":1,"token":2}`, false},
		{"second value", `{"id":1} {}`, false},
		{"null", `null`, false},
		{"empty", "", false},
		{"oversize", `{"id":1}` + strings.Repeat(" ", 32), false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var data struct {
				ID int `json:"id"`
			}
			r := httptest.NewRequest(http.MethodPost, "/", strings.NewReader(tc.body))
			if Object(http.MaxBytesReader(nil, r.Body, 32), &data) != tc.valid {
				t.Fatal("unexpected JSON acceptance")
			}
		})
	}
}

func TestDeviceKeyAcceptsOnlyCanonicalURLForm(t *testing.T) {
	key := bytes.Repeat([]byte{255}, 32)
	path := base64.RawURLEncoding.EncodeToString(key)
	want := base64.StdEncoding.EncodeToString(key)
	if got, ok := DeviceKey(path); !ok || got != want {
		t.Fatal("valid device key did not round trip")
	}
	for _, invalid := range []string{want, path + "=", " " + path, path[:42] + "_", path[:42] + "\n", path[:41]} {
		if _, ok := DeviceKey(invalid); ok {
			t.Fatalf("accepted invalid key %q", invalid)
		}
	}
}

func TestBearerRequiresOneCredential(t *testing.T) {
	for _, tc := range []struct {
		headers []string
		want    string
	}{
		{nil, ""},
		{[]string{"bearer token"}, "token"},
		{[]string{"Basic token"}, ""},
		{[]string{"Bearer a", "Bearer b"}, ""},
		{[]string{"Bearer a b"}, ""},
		{[]string{"Bearer " + strings.Repeat("x", 129)}, ""},
	} {
		r := httptest.NewRequest(http.MethodGet, "/", nil)
		for _, v := range tc.headers {
			r.Header.Add("Authorization", v)
		}
		if Bearer(r) != tc.want {
			t.Error("unexpected bearer parsing result")
		}
	}
}
