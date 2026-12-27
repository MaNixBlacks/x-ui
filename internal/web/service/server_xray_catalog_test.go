package service

import (
	"net/http"
	"net/http/httptest"
	"slices"
	"testing"
)

func TestGetXrayVersionsCatalogAndResolution(t *testing.T) {
	payload := `[
		{
			"tag_name": "v3.14.0-draft",
			"draft": true,
			"body": "Bundled Xray-core v28.1.1",
			"assets": [{"name": "Xray-linux-64.zip"}]
		},
		{
			"tag_name": "v3.14.0",
			"body": "Custom build of **3X-UI v3.14.0** with bundled **Xray-core v27.1.5 Karing Compatible**.",
			"assets": [{"name": "x-ui-linux-amd64.tar.gz"}, {"name": "Xray-linux-64.zip"}]
		},
		{
			"tag_name": "v3.13.0.5",
			"body": "Custom build of **3X-UI v3.13.0.5** with bundled **Xray-core v26.12.22+singbox Karing Compatible**.",
			"assets": [{"name": "x-ui-linux-amd64.tar.gz"}, {"name": "Xray-linux-64.zip"}]
		},
		{
			"tag_name": "v3.13.0.4",
			"body": "Custom build of **3X-UI v3.13.0.4** with bundled **Xray-core v26.12.22 Karing Compatible**.",
			"assets": [{"name": "x-ui-linux-amd64.tar.gz"}, {"name": "Xray-linux-64.zip"}]
		},
		{
			"tag_name": "v3.13.1",
			"body": "Custom build of **3X-UI v3.13.1** with bundled **Xray-core v26.12.22 Karing Compatible**.",
			"assets": [{"name": "x-ui-linux-amd64.tar.gz"}, {"name": "Xray-linux-64.zip"}]
		},
		{
			"tag_name": "xray-v26.7.28",
			"body": "Standalone Xray build",
			"assets": [{"name": "Xray-linux-64.zip"}]
		},
		{
			"tag_name": "v3.12.9",
			"body": "Panel-only release without Xray mention",
			"assets": [{"name": "x-ui-linux-amd64.tar.gz"}]
		},
		{
			"tag_name": "v26.6.1",
			"body": "",
			"assets": []
		}
	]`

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(payload))
	}))
	t.Cleanup(srv.Close)

	origReleases := xrayReleasesURL
	xrayReleasesURL = srv.URL
	t.Cleanup(func() { xrayReleasesURL = origReleases })

	svc := &ServerService{}
	versions, tagByVersion, err := svc.fetchXrayReleaseCatalog()
	if err != nil {
		t.Fatalf("fetchXrayReleaseCatalog: %v", err)
	}

	wantVersions := []string{"v27.1.5", "v26.12.22+singbox", "v26.12.22", "v26.7.28", "v26.6.1"}
	if !slices.Equal(versions, wantVersions) {
		t.Fatalf("versions = %v, want %v", versions, wantVersions)
	}

	wantTags := map[string]string{
		"v27.1.5":           "v3.14.0",
		"v26.12.22+singbox": "v3.13.0.5",
		"v26.12.22":         "v3.13.0.4", // newest release wins on dedup (not v3.13.1)
		"v26.7.28":          "xray-v26.7.28",
		"v26.6.1":           "v26.6.1",
	}
	for ver, wantTag := range wantTags {
		if got := tagByVersion[ver]; got != wantTag {
			t.Errorf("tagByVersion[%q] = %q, want %q", ver, got, wantTag)
		}
	}
	if _, leaked := tagByVersion["v3.13.0.5"]; leaked {
		t.Errorf("panel tag v3.13.0.5 leaked into Xray versions catalog")
	}
	if _, leaked := tagByVersion["v3.12.9"]; leaked {
		t.Errorf("panel-only tag v3.12.9 leaked into Xray versions catalog")
	}
}
