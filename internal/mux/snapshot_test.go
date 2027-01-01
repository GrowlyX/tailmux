package mux

import (
	"net/netip"
	"reflect"
	"testing"
	"time"
)

// A change to any field of a snapshot or of a device in it is a change:
// refresh rebuilds the router only when snapEqual says so.
func TestSnapEqual(t *testing.T) {
	full := func() Snapshot {
		return Snapshot{
			Name: "home", Suffix: "tail1234.ts.net", SplitDNS: []string{"corp.internal"},
			Peers: []Peer{{
				Name: "db", FQDN: "db.tail1234.ts.net", ID: "n1",
				IPs:    []netip.Addr{netip.MustParseAddr("100.64.0.2")},
				Routes: []netip.Prefix{netip.MustParsePrefix("10.0.0.0/24")},
			}},
		}
	}
	if !snapEqual(full(), full()) {
		t.Fatal("equal snapshots differ")
	}
	if a, b := (Snapshot{}), (Snapshot{SplitDNS: []string{}, Peers: []Peer{}}); !snapEqual(a, b) {
		t.Error("an empty list differs from none")
	}
	// Change each field in turn, so a new one can't be left out.
	var changes func(v reflect.Value, path string, check func(string))
	changes = func(v reflect.Value, path string, check func(string)) {
		for i := range v.NumField() {
			f, name := v.Field(i), path+v.Type().Field(i).Name
			old := reflect.New(f.Type()).Elem()
			old.Set(f)
			if f.Type() == reflect.TypeFor[time.Time]() {
				f.Set(reflect.ValueOf(time.Unix(1, 0)))
				check(name)
				f.Set(old)
				continue
			}
			switch f.Kind() {
			case reflect.Bool:
				f.SetBool(!f.Bool())
			case reflect.Int:
				f.SetInt(f.Int() + 1)
			case reflect.String:
				f.SetString(f.String() + "x")
			case reflect.Struct:
				changes(f, name+".", check)
				continue
			case reflect.Slice:
				f.Set(reflect.Append(f, reflect.Zero(f.Type().Elem())))
				check(name + " (longer)")
				f.Set(old)
				if e := f.Index(0); e.Kind() == reflect.Struct && e.NumField() > 0 && e.Type().PkgPath() == reflect.TypeFor[Peer]().PkgPath() {
					changes(e, name+"[0].", check)
					continue
				}
				f.Set(reflect.MakeSlice(f.Type(), 1, 1)) // same length, another value
			default:
				t.Fatalf("%s: add its kind (%s) to this test", name, f.Kind())
			}
			check(name)
			f.Set(old)
		}
	}
	a := full()
	changes(reflect.ValueOf(&a).Elem(), "", func(field string) {
		if snapEqual(a, full()) {
			t.Errorf("a change to %s goes unnoticed", field)
		}
	})
	if !snapEqual(a, full()) {
		t.Fatal("the test didn't restore the snapshot")
	}
}
