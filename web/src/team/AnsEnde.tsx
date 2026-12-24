import { useTranslation } from "react-i18next";
import { NavIcon } from "../components/navicons";

/** Back to the newest message, while the reader is further up (#953). */
export default function AnsEnde({ zeigen, onClick }: { zeigen: boolean; onClick: () => void }) {
  const { t } = useTranslation();
  if (!zeigen) return null;
  return (
    <div className="tm-ans-ende">
      <button type="button" onClick={onClick} aria-label={t("team.ansEnde")} title={t("team.ansEnde")}>
        <NavIcon name="arrowDown" />
      </button>
    </div>
  );
}
