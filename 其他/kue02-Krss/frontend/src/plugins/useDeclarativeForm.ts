import { useCallback, useState } from "react";
import {
  buildFormParams,
  clearExclusiveSiblings,
  initialFormValues,
  validateFormValues,
  type FormSpec,
  type FormValue,
  type FormValues,
} from "./declarative";

type ResolveText = (value: unknown) => string;

/** 受控声明式表单状态：初始值来自字段 default；非法输入/服务端错误由调用方展示。 */
export function useDeclarativeForm(spec: FormSpec) {
  const [values, setValues] = useState<FormValues>(() => initialFormValues(spec.fields));
  const [fieldErrors, setFieldErrors] = useState<Record<string, string>>({});
  const [invalid, setInvalid] = useState<Set<string>>(() => new Set());
  const [formError, setFormError] = useState<string | undefined>(undefined);

  const changeField = useCallback(
    (key: string, value: FormValue) => {
      setValues((previous) => clearExclusiveSiblings(spec.fields, previous, key, value));
      setFieldErrors((previous) => {
        if (!(key in previous)) return previous;
        const next = { ...previous };
        delete next[key];
        return next;
      });
      setInvalid((previous) => {
        if (!previous.has(key)) return previous;
        const next = new Set(previous);
        next.delete(key);
        return next;
      });
      setFormError(undefined);
    },
    [spec.fields],
  );

  const validate = useCallback(
    (requiredMessage: string, resolve: ResolveText) => {
      const result = validateFormValues(spec, values, requiredMessage, resolve);
      setFieldErrors(result.fieldErrors);
      setInvalid(new Set(result.invalid));
      setFormError(result.message);
      return result;
    },
    [spec, values],
  );

  const reset = useCallback(() => {
    setValues(initialFormValues(spec.fields));
    setFieldErrors({});
    setInvalid(new Set());
    setFormError(undefined);
  }, [spec.fields]);

  const params = useCallback(() => buildFormParams(spec, values), [spec, values]);

  return { values, changeField, fieldErrors, invalid, formError, setFormError, validate, reset, params };
}

