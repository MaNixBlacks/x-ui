package version

import "testing"

func TestCompareRejectsUnexpectedFormats(t *testing.T) {
	if _, ok := Compare("latest", "2.9.3"); ok {
		t.Fatal("expected non-semver latest tag to be rejected")
	}
	if _, ok := Compare("v2.9", "2.9.3"); ok {
		t.Fatal("expected short version to be rejected")
	}
	if _, ok := Compare("v3.13.0.4.1", "3.13.0.4"); ok {
		t.Fatal("expected 5-part version to be rejected")
	}
}

func TestCompareFourPartVersions(t *testing.T) {
	cases := []struct {
		a, b string
		want int
	}{
		{"v3.13.0.4", "v3.13.0.3", 1},
		{"3.13.0.3", "v3.13.0.4", -1},
		{"v3.13.0.0", "v3.13.0", 0},
		{"v3.13.0.1", "v3.13.0", 1},
		{"v3.13.1.0", "v3.13.0.9", 1},
		{"v3.13.0.4", "3.13.0.4", 0},
	}
	for _, tc := range cases {
		got, ok := Compare(tc.a, tc.b)
		if !ok || got != tc.want {
			t.Errorf("Compare(%q, %q) = (%d, %v), want (%d, true)", tc.a, tc.b, got, ok, tc.want)
		}
	}
}
