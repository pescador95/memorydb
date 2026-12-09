package config

import (
	"os"
	"testing"
)

func TestLoadUsesDefaultMetricsAddress(t *testing.T) {
	setDefaultEnvironment(t)

	previous, exists := os.LookupEnv(envMetricsAddress)
	if err := os.Unsetenv(envMetricsAddress); err != nil {
		t.Fatalf("Unsetenv() error = %v", err)
	}

	t.Cleanup(func() {
		if exists {
			_ = os.Setenv(envMetricsAddress, previous)
		} else {
			_ = os.Unsetenv(envMetricsAddress)
		}
	})

	got, err := loadWithResourceConfig(resourceLoader(validResourceConfig()))
	if err != nil {
		t.Fatalf("loadWithResourceConfig() error = %v", err)
	}

	if got.MetricsAddress != defaultMetricsAddress {
		t.Errorf(
			"MetricsAddress = %q, want %q",
			got.MetricsAddress,
			defaultMetricsAddress,
		)
	}
}

func TestLoadDisablesMetricsWhenAddressIsEmpty(t *testing.T) {
	setDefaultEnvironment(t)
	t.Setenv(envMetricsAddress, "")

	got, err := loadWithResourceConfig(resourceLoader(validResourceConfig()))
	if err != nil {
		t.Fatalf("loadWithResourceConfig() error = %v", err)
	}

	if got.MetricsAddress != "" {
		t.Errorf("MetricsAddress = %q, want empty", got.MetricsAddress)
	}
}

func TestLoadUsesMetricsAddressFromEnvironment(t *testing.T) {
	setDefaultEnvironment(t)
	t.Setenv(envMetricsAddress, ":9090")

	got, err := loadWithResourceConfig(resourceLoader(validResourceConfig()))
	if err != nil {
		t.Fatalf("loadWithResourceConfig() error = %v", err)
	}

	if got.MetricsAddress != ":9090" {
		t.Errorf("MetricsAddress = %q, want %q", got.MetricsAddress, ":9090")
	}
}
