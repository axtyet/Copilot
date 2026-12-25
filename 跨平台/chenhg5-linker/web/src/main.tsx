import React from "react";
import ReactDOM from "react-dom/client";
import App from "./App";
import { AppStateProvider } from "./state";
import { ToastProvider } from "./components/ui";
import { I18nProvider } from "./i18n";
import "./index.css";
import { applyAccent, applyTheme, getAccent, getTheme } from "./theme";

applyTheme(getTheme());
applyAccent(getAccent());

ReactDOM.createRoot(document.getElementById("root")!).render(
  <React.StrictMode>
    <I18nProvider>
      <ToastProvider>
        <AppStateProvider>
          <App />
        </AppStateProvider>
      </ToastProvider>
    </I18nProvider>
  </React.StrictMode>,
);
