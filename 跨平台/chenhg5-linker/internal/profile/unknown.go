package profile

import (
	"reflect"
	"sort"
	"strings"
)

// UnknownKeys lists, as dotted paths, the keys v (a profile or a part of
// one, decoded from YAML) holds in its inline maps for keys this version
// does not know: Unknown on each part, Extra on Profile. A profile keeps
// them so a newer Linker's settings survive a save here. Input that must
// be exact (an override a person gives) refuses them instead.
func UnknownKeys(v any) []string {
	var out []string
	unknownKeys(reflect.ValueOf(v), "", &out)
	sort.Strings(out)
	return out
}

func unknownKeys(v reflect.Value, path string, out *[]string) {
	switch v.Kind() {
	case reflect.Pointer, reflect.Interface:
		if !v.IsNil() {
			unknownKeys(v.Elem(), path, out)
		}
	case reflect.Slice, reflect.Array:
		for i := 0; i < v.Len(); i++ {
			unknownKeys(v.Index(i), path, out)
		}
	case reflect.Struct:
		t := v.Type()
		for i := 0; i < t.NumField(); i++ {
			f := t.Field(i)
			if !f.IsExported() {
				continue
			}
			tag := f.Tag.Get("yaml")
			if strings.Contains(tag, ",inline") && f.Type.Kind() == reflect.Map {
				for _, k := range v.Field(i).MapKeys() {
					*out = append(*out, join(path, k.String()))
				}
				continue
			}
			name := strings.Split(tag, ",")[0]
			if name == "-" {
				continue
			}
			p := path
			if !strings.Contains(tag, ",inline") {
				if name == "" {
					name = strings.ToLower(f.Name)
				}
				p = join(path, name)
			}
			unknownKeys(v.Field(i), p, out)
		}
	}
}

func join(path, key string) string {
	if path == "" {
		return key
	}
	return path + "." + key
}
