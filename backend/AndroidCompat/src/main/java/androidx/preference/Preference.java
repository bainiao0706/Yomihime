package androidx.preference;

/*
 * Copyright (C) Contributors to the Suwayomi project
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

import android.content.Context;
import android.content.SharedPreferences;
import com.fasterxml.jackson.annotation.JsonIgnore;

import java.util.HashSet;
import java.util.Set;

/**
 * A minimal implementation of androidx.preference.Preference
 */
public class Preference {
    // reference: https://android.googlesource.com/platform/frameworks/support/+/996971f962fcd554339a7cb2859cef9ca89dbcb7/preference/preference/src/main/java/androidx/preference/Preference.java
    // Note: `Preference` doesn't actually hold or persist the value, `OnPreferenceChangeListener` is called and it's up to the extension to persist it.

    @JsonIgnore
    protected Context context;

    private boolean isVisible = true;
    private boolean isEnabled = true;
    private String key;
    private CharSequence title;
    private CharSequence summary;
    private Object defaultValue;

    /** Tachidesk specific API */
    @JsonIgnore
    private SharedPreferences sharedPreferences;

    @JsonIgnore
    public OnPreferenceChangeListener onChangeListener;

    @JsonIgnore
    public OnPreferenceClickListener onClickListener;

    public Preference(Context context) {
        this.context = context;
    }

    public Context getContext() {
        return context;
    }

    public void setOnPreferenceChangeListener(OnPreferenceChangeListener onPreferenceChangeListener) {
        this.onChangeListener = onPreferenceChangeListener;
    }

    @JsonIgnore
    public OnPreferenceChangeListener getOnPreferenceChangeListener() {
        return onChangeListener;
    }

    public void setOnPreferenceClickListener(OnPreferenceClickListener onPreferenceClickListener) {
        this.onClickListener = onPreferenceClickListener;
    }

    @JsonIgnore
    public OnPreferenceClickListener getOnPreferenceClickListener() {
        return onClickListener;
    }

    public CharSequence getTitle() {
        return title;
    }

    public void setTitle(CharSequence title) {
        this.title = title;
    }

    public CharSequence getSummary() {
        return summary;
    }

    public void setSummary(CharSequence summary) {
        this.summary = summary;
    }

    public void setEnabled(boolean enabled) {
        isEnabled = enabled;
    }

    public boolean isEnabled() {
        return isEnabled;
    }

    public String getKey() {
        return key;
    }

    public void setKey(String key) {
        this.key = key;
    }

    public void setDefaultValue(Object defaultValue) {
        this.defaultValue = defaultValue;
    }

    public boolean callChangeListener(Object newValue) {
        return onChangeListener == null || onChangeListener.onPreferenceChange(this, newValue);
    }

    public Object getDefaultValue() {
        return defaultValue;
    }

    /** Tachidesk specific API */
    public String getDefaultValueType() {
        if (defaultValue == null) {
            return "None";
        }
        if (defaultValue instanceof Set) {
            return "Set<String>";
        }
        if (defaultValue instanceof Boolean) {
            return "Boolean";
        }
        if (defaultValue instanceof CharSequence) {
            return "String";
        }
        return defaultValue.getClass().getSimpleName();
    }

    /** Tachidesk specific API */
    public SharedPreferences getSharedPreferences() {
        return sharedPreferences;
    }

    public void setVisible(boolean visible) {
        isVisible = visible;
    }

    public boolean getVisible() {
        return isVisible;
    }

    /** Tachidesk specific API */
    public void setSharedPreferences(SharedPreferences sharedPreferences) {
        this.sharedPreferences = sharedPreferences;
    }

    public interface OnPreferenceChangeListener {
        boolean onPreferenceChange(Preference preference, Object newValue);
    }

    public interface OnPreferenceClickListener {
        boolean onPreferenceClick(Preference preference);
    }

    /** Tachidesk specific API */
    @SuppressWarnings("unchecked")
    public Object getCurrentValue() {
        String type = getDefaultValueType();
        if (key == null || sharedPreferences == null) {
            if (defaultValue != null) {
                return defaultValue;
            }
            return switch (type) {
                case "String" -> "";
                case "Boolean" -> false;
                case "Set<String>" -> new HashSet<>();
                default -> null;
            };
        }
        return switch (type) {
            case "String" -> sharedPreferences.getString(
                    key,
                    defaultValue != null ? defaultValue.toString() : null
            );
            case "Boolean" -> sharedPreferences.getBoolean(
                    key,
                    defaultValue instanceof Boolean && (Boolean) defaultValue
            );
            case "Set<String>" -> sharedPreferences.getStringSet(
                    key,
                    defaultValue instanceof Set ? (Set<String>) defaultValue : null
            );
            default -> sharedPreferences.getAll().get(key);
        };
    }

    /** Tachidesk specific API */
    @SuppressWarnings("unchecked")
    public void saveNewValue(Object value) {
        if (key == null || sharedPreferences == null) {
            return;
        }
        if (value == null) {
            sharedPreferences.edit().remove(key).apply();
            return;
        }
        String type = getDefaultValueType();
        if ("None".equals(type)) {
            if (value instanceof Boolean) {
                type = "Boolean";
            } else if (value instanceof Set) {
                type = "Set<String>";
            } else if (value instanceof CharSequence) {
                type = "String";
            }
        }
        switch (type) {
            case "String" -> sharedPreferences.edit().putString(key, value.toString()).apply();
            case "Boolean" -> sharedPreferences.edit().putBoolean(key, (Boolean) value).apply();
            case "Set<String>" ->
                    sharedPreferences.edit().putStringSet(key, (Set<String>) value).apply();
            default -> {
                if (value instanceof Boolean) {
                    sharedPreferences.edit().putBoolean(key, (Boolean) value).apply();
                } else if (value instanceof Set) {
                    sharedPreferences.edit().putStringSet(key, (Set<String>) value).apply();
                } else if (value instanceof Integer) {
                    sharedPreferences.edit().putInt(key, (Integer) value).apply();
                } else if (value instanceof Long) {
                    sharedPreferences.edit().putLong(key, (Long) value).apply();
                } else if (value instanceof Float) {
                    sharedPreferences.edit().putFloat(key, (Float) value).apply();
                } else {
                    sharedPreferences.edit().putString(key, value.toString()).apply();
                }
            }
        }
    }
}
